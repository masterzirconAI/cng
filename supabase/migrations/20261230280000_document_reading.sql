-- Automatic reading of documents. Each stored version gets a job, taken by the worker (python -m app.worker),
-- which reads the file on the server and writes back its text and fields. A person can then correct and validate them.

-- One row, set by the platform operators.
create table documents.ocr_settings (
  id boolean primary key default true check (id),
  is_enabled boolean not null default true,
  languages text not null default 'fra+eng' check (languages ~ '^[a-z_]{3,}(\+[a-z_]{3,}){0,4}$'),
  max_pages integer not null default 20 check (max_pages between 1 and 200),
  page_timeout integer not null default 60 check (page_timeout between 5 and 600),
  max_attempts integer not null default 3 check (max_attempts between 1 and 10),
  review_threshold numeric(3,2) not null default 0.80 check (review_threshold between 0 and 1),
  worker_seen_at timestamptz,
  updated_at timestamptz not null default now()
);
alter table documents.ocr_settings enable row level security;
revoke all on documents.ocr_settings from anon, authenticated;
insert into documents.ocr_settings default values;

alter table documents.ocr_jobs
  alter column engine drop not null,
  add column version_id uuid not null references documents.document_versions(id) on delete cascade,
  add column run_after timestamptz not null default now(), add column started_at timestamptz, add column finished_at timestamptz,
  add column pages integer, add column confidence numeric(3,2), add column document_type text,
  add column review_status text not null default 'none' check (review_status in ('none', 'to_review', 'validated', 'rejected')),
  add column reviewed_by uuid references auth.users(id) on delete set null, add column reviewed_at timestamptz,
  add unique (version_id), add check (status in ('queued', 'running', 'done', 'failed', 'skipped'));
create index on documents.ocr_jobs (run_after) where status in ('queued', 'running');
create index on documents.ocr_jobs (tenant_id, document_id);
-- A document has one current job; those of older versions are skipped.
create unique index one_reading_per_document on documents.ocr_jobs (document_id) where status <> 'skipped';

alter table documents.ocr_extractions
  add column corrected_value text, add column corrected_by uuid references auth.users(id) on delete set null,
  add unique (ocr_job_id, field_key);

create or replace function documents.finish_upload(p_tenant uuid, p_actor uuid, p_version_id uuid, p_stored boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v documents.document_versions; d documents.records;
begin
  select * into d from documents.records where tenant_id = p_tenant
    and id = (select document_id from documents.document_versions where id = p_version_id) for update;
  select * into v from documents.document_versions where tenant_id = p_tenant and id = p_version_id and created_by = p_actor and status = 'pending';
  if v.id is null then raise exception 'Envoi introuvable.' using errcode = 'P0002'; end if;
  update documents.document_versions set status = case when p_stored then 'stored' else 'failed' end where id = v.id;
  if not p_stored then return; end if;
  if v.version_number > d.current_version then
    update documents.records set current_version = v.version_number, file_name = v.file_name, mime_type = v.mime_type,
      file_size = v.file_size, checksum_sha256 = v.checksum_sha256, updated_at = now(),
      ocr_text = null where id = d.id;  -- the text of the previous version no longer describes the document
    update documents.ocr_jobs set status = 'skipped' where document_id = d.id;
    insert into documents.ocr_jobs (tenant_id, document_id, version_id, status) select p_tenant, d.id, v.id, 'queued' from documents.ocr_settings where is_enabled;
  end if;
  perform private.log(p_tenant, p_actor, 'document.uploaded', 'document', d.id, jsonb_build_object('name', d.title, 'version', v.version_number));
end $$;

drop function documents.list(uuid, uuid, uuid, text, text, boolean, int, int);
create function documents.list(p_tenant uuid, p_actor uuid, p_entity uuid, p_module text, p_search text, p_archived boolean, p_to_review boolean, p_offset int, p_limit int) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.updated_at desc, x.id), '[]') from (
    select d.id, d.entity_id, d.module_code as module, d.title, d.file_name, d.mime_type, d.file_size, d.classification, d.current_version,
      d.status = 'archived' as archived, d.created_at, d.updated_at,
      private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true) as can_manage, j.status as reading, j.review_status
    from documents.records d left join documents.ocr_jobs j on j.document_id = d.id and j.status <> 'skipped'
    where d.tenant_id = p_tenant and d.current_version > 0 and (d.status = 'archived') = p_archived
      and (p_entity is null or d.entity_id = p_entity) and (p_module is null or d.module_code = p_module)
      and (p_search = '' or strpos(lower(d.title || ' ' || d.file_name), lower(p_search)) > 0
        or to_tsvector('simple', coalesce(d.ocr_text, '')) @@ plainto_tsquery('simple', p_search))
      and (not p_to_review or j.review_status = 'to_review')
      and private.can_read_document(p_actor, d)
    order by d.updated_at desc, d.id offset p_offset limit p_limit) x
$$;

-- The worker ----------------------------------------------------------------------------------

-- Gives the next job, one worker at a time for each. A job whose worker stopped is taken again after 30 minutes.
create function documents.claim_reading() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s documents.ocr_settings; j documents.ocr_jobs;
begin
  update documents.ocr_settings set worker_seen_at = now() where id returning * into s;
  if not s.is_enabled then return null; end if;
  update documents.ocr_jobs set status = 'failed', finished_at = now(), error_message = 'La lecture s''est arrêtée plusieurs fois.'
    where status = 'running' and started_at < now() - interval '30 minutes' and attempts >= s.max_attempts;
  select * into j from documents.ocr_jobs where (status = 'queued' and run_after <= now()) or (status = 'running' and started_at < now() - interval '30 minutes')
    order by run_after for update skip locked limit 1;
  if j.id is null then return null; end if;
  update documents.ocr_jobs set status = 'running', started_at = now(), finished_at = null, attempts = attempts + 1 where id = j.id returning * into j;
  return (select jsonb_build_object('id', j.id, 'attempt', j.attempts, 'storage_key', v.storage_path, 'provider', v.storage_provider, 'checksum', v.checksum_sha256, 'mime_type', v.mime_type,
    'languages', s.languages, 'max_pages', s.max_pages, 'page_timeout', s.page_timeout) from documents.document_versions v where v.id = j.version_id);
end $$;

-- The attempt number discards the late answer of a worker whose job was given to another.
create function documents.finish_reading(p_id uuid, p_attempt integer, p_engine text, p_pages integer, p_confidence numeric, p_document_type text, p_text text, p_fields jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare j documents.ocr_jobs; v_document uuid; v_limit numeric;
begin
  select document_id into v_document from documents.ocr_jobs where id = p_id;
  perform 1 from documents.records where id = v_document for update;  -- same order as an upload
  select * into j from documents.ocr_jobs where id = p_id and status = 'running' and attempts = p_attempt for update;
  if j.id is null then return; end if;
  select review_threshold into v_limit from documents.ocr_settings;
  delete from documents.ocr_extractions where ocr_job_id = p_id;
  insert into documents.ocr_extractions (tenant_id, ocr_job_id, field_key, field_value, confidence)
    select j.tenant_id, p_id, key, value ->> 0, (value ->> 1)::numeric from jsonb_each(p_fields);
  update documents.ocr_jobs set status = 'done', finished_at = now(), engine = p_engine, pages = p_pages, confidence = p_confidence, document_type = p_document_type, error_message = null,
    review_status = case when p_text = '' then 'none' when p_confidence < v_limit then 'to_review'
      when p_document_type in ('invoice', 'credit_note') and (not p_fields ?& array['number', 'invoice_date', 'total_ht', 'total_ttc']
        or exists (select 1 from documents.ocr_extractions where ocr_job_id = p_id and confidence < v_limit)) then 'to_review' else 'none' end where id = p_id;
  update documents.records set ocr_text = nullif(p_text, '') where id = v_document;
end $$;

-- p_final: trying again would not help.
create function documents.fail_reading(p_id uuid, p_attempt integer, p_message text, p_final boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update documents.ocr_jobs set error_message = left(p_message, 1000),
    status = case when p_final or attempts >= (select max_attempts from documents.ocr_settings) then 'failed' else 'queued' end,
    run_after = now() + interval '1 minute' * power(4, attempts), finished_at = now()
  where id = p_id and status = 'running' and attempts = p_attempt;
end $$;

-- People --------------------------------------------------------------------------------------

create function documents.get_reading(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare d documents.records;
begin
  select * into d from documents.records where tenant_id = p_tenant and id = p_id and current_version > 0;
  if d.id is null or not private.can_read_document(p_actor, d) then raise exception 'Document introuvable.' using errcode = 'P0002'; end if;
  return (select jsonb_build_object('status', j.status, 'engine', j.engine, 'pages', j.pages, 'confidence', j.confidence, 'document_type', j.document_type,
      'error', case when j.status = 'failed' then j.error_message end, 'review_status', j.review_status, 'reviewed_by', private.email_of(j.reviewed_by), 'reviewed_at', j.reviewed_at,
      'text', coalesce(d.ocr_text, ''),
      'fields', (select coalesce(jsonb_agg(jsonb_build_object('key', x.field_key, 'value', coalesce(x.corrected_value, x.field_value), 'read_value', x.field_value, 'confidence', x.confidence,
          'corrected', x.corrected_value is not null) order by x.field_key), '[]') from documents.ocr_extractions x where x.ocr_job_id = j.id))
    from documents.ocr_jobs j where j.document_id = p_id and j.status <> 'skipped');
end $$;

-- p_fields holds every field as the person left it. Only what differs from the reading is kept as a correction.
create function documents.review_reading(p_tenant uuid, p_actor uuid, p_id uuid, p_validated boolean, p_fields jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id); j documents.ocr_jobs; v_corrected text[];
begin
  select * into j from documents.ocr_jobs where document_id = p_id and status = 'done' for update;
  if j.id is null then raise exception 'Ce document n''a pas encore été lu.'; end if;
  if p_validated then
    insert into documents.ocr_extractions as x (tenant_id, ocr_job_id, field_key, corrected_value, corrected_by)
      select p_tenant, j.id, key, value, p_actor from jsonb_each_text(p_fields)
    on conflict (ocr_job_id, field_key) do update set corrected_value = nullif(excluded.corrected_value, x.field_value),
      corrected_by = case when excluded.corrected_value is distinct from x.field_value then p_actor end;
    delete from documents.ocr_extractions where ocr_job_id = j.id and field_value is null and trim(coalesce(corrected_value, '')) = '';
    v_corrected := array(select field_key from documents.ocr_extractions where ocr_job_id = j.id and corrected_value is not null order by 1);
  end if;
  update documents.ocr_jobs set review_status = case when p_validated then 'validated' else 'rejected' end, reviewed_by = p_actor, reviewed_at = now() where id = j.id;
  perform private.log(p_tenant, p_actor, case when p_validated then 'reading.validated' else 'reading.rejected' end, 'document', p_id,
    jsonb_build_object('name', d.title, 'corrected', to_jsonb(v_corrected)));
end $$;

create function documents.restart_reading(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id); j documents.ocr_jobs;
begin
  if not (select is_enabled from documents.ocr_settings) then raise exception 'La lecture automatique est désactivée.'; end if;
  select * into j from documents.ocr_jobs where document_id = p_id and status <> 'skipped' for update;
  if j.status in ('queued', 'running') then raise exception 'La lecture est déjà en cours.'; end if;
  delete from documents.ocr_jobs where id = j.id;
  insert into documents.ocr_jobs (tenant_id, document_id, version_id, status)
    select p_tenant, p_id, id, 'queued' from documents.document_versions where document_id = p_id and version_number = d.current_version;
  update documents.records set ocr_text = null where id = p_id;
  perform private.log(p_tenant, p_actor, 'reading.restarted', 'document', p_id, jsonb_build_object('name', d.title));
end $$;

-- Operators: figures only, never the content of a company's documents.
create function documents.reading_monitor(p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select jsonb_build_object('settings', to_jsonb(s) - 'id' - 'worker_seen_at' - 'updated_at', 'worker_seen_at', s.worker_seen_at,
      'worker_active', coalesce(s.worker_seen_at > now() - interval '2 minutes', false)) from documents.ocr_settings s)
    || (select jsonb_build_object('queued', count(*) filter (where status = 'queued'), 'running', count(*) filter (where status = 'running'), 'failed', count(*) filter (where status = 'failed'),
      'done', count(*) filter (where status = 'done'), 'to_review', count(*) filter (where status = 'done' and review_status = 'to_review'),
      'oldest_queued_at', min(created_at) filter (where status = 'queued'), 'average_confidence', round(avg(confidence) filter (where status = 'done'), 2),
      'average_seconds', round(avg(extract(epoch from finished_at - started_at)) filter (where status = 'done'), 1)) from documents.ocr_jobs);
end $$;

create function documents.save_reading_settings(p_actor uuid, p_data jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare r documents.ocr_settings := jsonb_populate_record(null::documents.ocr_settings, p_data);
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  update documents.ocr_settings set is_enabled = r.is_enabled, languages = r.languages, max_pages = r.max_pages, page_timeout = r.page_timeout,
    max_attempts = r.max_attempts, review_threshold = r.review_threshold, updated_at = now() where id;
end $$;

-- What was stored before this version is read too.
insert into documents.ocr_jobs (tenant_id, document_id, version_id, status)
  select v.tenant_id, v.document_id, v.id, 'queued' from documents.document_versions v join documents.records d on d.id = v.document_id and d.current_version = v.version_number;

revoke all on all functions in schema documents from public, anon, authenticated;
grant execute on all functions in schema documents to service_role;
