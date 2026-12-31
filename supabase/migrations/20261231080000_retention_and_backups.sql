-- How long documents are kept, their permanent deletion, the antivirus rule, and the record of backups.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('documents.antivirus_required', 'platform', 'Documents', 2, 'Refuser les fichiers quand l''antivirus ne répond pas', 'L''antivirus fonctionne dès que son adresse est placée sur le serveur, dans CLAMAV_HOST.', 'boolean', 'true', null, null),
  ('backup.enabled', 'platform', 'Sauvegarde', 1, 'Sauvegarder chaque jour', 'Il faut aussi, sur le serveur, BACKUP_ROOT et BACKUP_DATABASE_URL.', 'boolean', 'false', null, null),
  ('backup.hour', 'platform', 'Sauvegarde', 2, 'À partir de quelle heure', 'Heure de Paris.', 'integer', '2', 0, 23),
  ('backup.keep', 'platform', 'Sauvegarde', 3, 'Nombre de sauvegardes gardées', '', 'integer', '14', 1, 365),
  ('backup.alert_to', 'platform', 'Sauvegarde', 4, 'E-mail à prévenir en cas d''échec', '', 'text', '""', null, 200);

-- Keeping documents ------------------------------------------------------------------------------

create table documents.retention_rules (
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  module_code text not null references documents.modules(code),
  years smallint not null check (years between 1 and 100),
  primary key (tenant_id, module_code)
);
alter table documents.retention_rules enable row level security;
revoke all on documents.retention_rules from public, anon, authenticated;

alter table documents.records
  add column keep_until date,     -- chosen for this document; replaces the rule of its module
  add column hold_reason text check (trim(hold_reason) <> ''),  -- dispute or inspection: nothing can delete it
  add column destroyed_at timestamptz;
create index on documents.records (tenant_id, keep_until) where current_version > 0;

-- The file goes, its fingerprint and dates stay as evidence of what was destroyed.
alter table documents.document_versions drop constraint document_versions_status_check;
alter table documents.document_versions add constraint document_versions_status_check check (status in ('pending', 'stored', 'failed', 'deleting', 'deleted'));
alter table documents.document_versions add column deleted_at timestamptz;
create index on documents.document_versions (created_at) where status = 'deleting';
create or replace function documents.protect_version() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.status in ('deleting', 'deleted') and exists (select 1 from documents.records where id = old.document_id and destroyed_at is not null)
    and (to_jsonb(new) - '{status,file_name,deleted_at}'::text[]) = (to_jsonb(old) - '{status,file_name,deleted_at}'::text[]) then return new; end if;
  if old.status in ('stored', 'deleting', 'deleted') or (to_jsonb(new) - 'status') <> (to_jsonb(old) - 'status') then
    raise exception 'Une version enregistrée ne peut pas être modifiée.';
  end if;
  return new;
end $$;

-- Null: kept for ever.
create function private.document_due(d documents.records) returns date language sql stable set search_path = '' as $$
  select coalesce(d.keep_until, (select ((v.created_at at time zone 'Europe/Paris')::date + make_interval(years => r.years))::date
    from documents.retention_rules r join documents.document_versions v on v.document_id = d.id and v.version_number = d.current_version
    where r.tenant_id = d.tenant_id and r.module_code = d.module_code))
$$;

create function private.can_destroy(p_actor uuid, d documents.records) returns boolean language sql stable set search_path = '' as $$
  select private.has_permission(d.tenant_id, p_actor, 'tenant.manage') and private.can_file(d.tenant_id, p_actor, d.entity_id, d.module_code, true)
$$;

create function documents.get_retention(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'tenant.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object(
    'rules', (select jsonb_agg(jsonb_build_object('module', m.code, 'years', r.years) order by m.code) from documents.modules m left join documents.retention_rules r on r.module_code = m.code and r.tenant_id = p_tenant),
    'due', (select coalesce(jsonb_agg(to_jsonb(x) order by x.due_on, x.title), '[]') from (
      select d.id, d.title, d.module_code as module, d.entity_id, private.document_due(d) as due_on, d.hold_reason from documents.records d
      where d.tenant_id = p_tenant and d.current_version > 0 and private.document_due(d) <= billing.today() and private.can_destroy(p_actor, d) order by due_on limit 200) x));
end $$;

create function documents.save_retention(p_tenant uuid, p_actor uuid, p_rules jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'tenant.manage');
  delete from documents.retention_rules where tenant_id = p_tenant;
  insert into documents.retention_rules select p_tenant, x ->> 'module', (x ->> 'years')::smallint from jsonb_array_elements(p_rules) x where x ->> 'years' is not null;
  perform private.log(p_tenant, p_actor, 'document.retention_rules', 'document', null, jsonb_build_object('rules', p_rules));
end $$;

create function documents.keep_document(p_tenant uuid, p_actor uuid, p_id uuid, p_keep_until date, p_hold_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id);
begin
  update documents.records set keep_until = p_keep_until, hold_reason = nullif(trim(p_hold_reason), ''), updated_at = now() where id = p_id;
  perform private.log(p_tenant, p_actor, 'document.retention_changed', 'document', p_id, jsonb_strip_nulls(jsonb_build_object('name', d.title, 'keep_until', p_keep_until, 'hold', nullif(trim(p_hold_reason), ''))));
end $$;

-- Always asked by a person. Either the time to keep it has passed, or nothing asks to keep it and it was archived first.
create function documents.destroy(p_tenant uuid, p_actor uuid, p_ids uuid[]) returns void
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; d documents.records; v_due date;
begin
  foreach v_id in array p_ids loop
    d := private.lock_document_record(p_tenant, p_actor, v_id);
    if not private.can_destroy(p_actor, d) then raise exception 'not_authorized' using errcode = '42501'; end if;
    v_due := private.document_due(d);
    if d.hold_reason is not null then raise exception '« % » est bloqué : %', d.title, d.hold_reason; end if;
    if v_due > billing.today() then raise exception '« % » doit être gardé jusqu''au %.', d.title, private.day(v_due); end if;
    if v_due is null and d.status <> 'archived' then raise exception 'Archivez « % » avant de le supprimer.', d.title; end if;
    if exists (select 1 from documents.signature_requests where document_id = v_id and status in ('open', 'sealing', 'storing')) then raise exception 'Une signature est en cours sur « % ».', d.title; end if;
    perform private.log(p_tenant, p_actor, 'document.destroyed', 'document', v_id, jsonb_build_object('name', d.title, 'version', d.current_version));
    delete from documents.signature_requests where document_id = v_id;
    delete from documents.comments where document_id = v_id;
    delete from documents.approvals where document_id = v_id;
    delete from documents.reader_grants where document_id = v_id;
    delete from documents.guest_links where document_id = v_id;
    delete from documents.ocr_jobs where document_id = v_id;
    update documents.records set destroyed_at = now(), current_version = 0, status = 'archived', title = 'Document supprimé', file_name = 'supprimé', ocr_text = null, updated_at = now() where id = v_id;
    update documents.document_versions set status = 'deleting', file_name = 'supprimé' where document_id = v_id and status <> 'deleted';
  end loop;
end $$;

-- The worker removes the files one by one. One that fails is tried again an hour later.
alter table documents.document_versions add column delete_after timestamptz;
create function documents.claim_deletion() returns jsonb language plpgsql security definer set search_path = '' as $$
declare v documents.document_versions;
begin
  select * into v from documents.document_versions where status = 'deleting' and coalesce(delete_after, now()) <= now() order by created_at limit 1 for update skip locked;
  if v.id is null then return null; end if;
  update documents.document_versions set delete_after = now() + interval '1 hour' where id = v.id;
  return jsonb_build_object('id', v.id, 'storage_key', v.storage_path, 'provider', v.storage_provider);
end $$;
create function documents.finish_deletion(p_id uuid) returns void language sql security definer set search_path = '' as $$
  update documents.document_versions set status = 'deleted', deleted_at = now() where id = p_id and status = 'deleting'
$$;

select pg_temp.patch('documents.list_versions'::regproc, '(v.status <> ''pending''', 'v.status not in (''deleting'', ''deleted'') and (v.status <> ''pending''');
select pg_temp.patch('documents.get'::regproc, '''versions'', (select', '''due_on'', private.document_due(d), ''keep_until'', d.keep_until, ''hold_reason'', d.hold_reason, ''can_destroy'', private.can_destroy(p_actor, d), ''versions'', (select');

create function documents.run_retention() returns void language sql security definer set search_path = '' as $$
  select private.notify_holders(x.tenant_id, 'tenant.manage', null, null, 'documents', 'Documents arrivés en fin de conservation', x.total || ' à revoir dans Documents, Conservation.', 'retention:' || to_char(billing.today(), 'YYYY-MM'))
  from (select d.tenant_id, count(*) as total from documents.records d join platform.tenants t on t.id = d.tenant_id and t.status in ('trial', 'active')
    where d.current_version > 0 and d.hold_reason is null and private.document_due(d) <= billing.today() group by d.tenant_id) x
$$;

-- Backups of the whole platform --------------------------------------------------------------------

create table core.backups (
  id uuid primary key default gen_random_uuid(),
  status text not null default 'running' check (status in ('requested', 'running', 'done', 'failed')),
  requested_by uuid references auth.users(id) on delete set null,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  name text,
  database_bytes bigint,
  files integer,
  files_added integer,
  error text
);
create index idx_backups_author on core.backups (requested_by);
create unique index idx_backups_one on core.backups ((true)) where status in ('requested', 'running');
alter table core.backups enable row level security;
revoke all on core.backups from public, anon, authenticated;

-- The next backup to make: one asked by the Pilot, or the one of the day. A failure is tried again after an hour.
create function core.claim_backup(p_force boolean default false) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_now timestamp := now() at time zone 'Europe/Paris';
begin
  perform pg_advisory_xact_lock(hashtext('core.claim_backup'));
  update core.backups set status = 'failed', finished_at = now(), error = 'La sauvegarde s''est arrêtée avant la fin.' where status = 'running' and started_at < now() - interval '12 hours';
  if exists (select 1 from core.backups where status = 'running') then return null; end if;
  update core.backups set status = 'running', started_at = now() where status = 'requested' returning id into v_id;
  if v_id is not null then return v_id; end if;
  if not p_force and (not private.setting_on(null, 'backup.enabled') or extract(hour from v_now) < private.setting_number(null, 'backup.hour')
      or exists (select 1 from core.backups where (status = 'done' and (started_at at time zone 'Europe/Paris')::date = v_now::date) or (status = 'failed' and finished_at > now() - interval '1 hour'))) then return null; end if;
  insert into core.backups default values returning id into v_id;
  return v_id;
end $$;

create function core.finish_backup(p_id uuid, p_name text, p_database_bytes bigint, p_files integer, p_files_added integer, p_error text) returns void language sql security definer set search_path = '' as $$
  update core.backups set status = case when p_error is null then 'done' else 'failed' end, finished_at = now(), name = p_name, database_bytes = p_database_bytes, files = p_files, files_added = p_files_added, error = left(p_error, 500)
  where id = p_id and status = 'running'
$$;

create function core.request_backup(p_actor uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  insert into core.backups (status, requested_by) values ('requested', p_actor) on conflict do nothing;
  if not found then raise exception 'Une sauvegarde est déjà en cours.'; end if;
end $$;

create function core.list_backups(p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(b) - 'requested_by' order by b.started_at desc), '[]') from (select * from core.backups order by started_at desc limit 20) b);
end $$;

-- Every file of every company, page by page. Those destroyed since are listed too, for the copies to go.
create function documents.all_files(p_after uuid, p_limit integer) returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.id), '[]') from (select id, storage_path as storage_key, storage_provider as provider, checksum_sha256 as checksum, mime_type, status, deleted_at
    from documents.document_versions where status in ('stored', 'deleted') and (p_after is null or id > p_after) order by id limit p_limit) x
$$;

do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where (p.pronamespace = 'documents'::regnamespace and p.proname in ('get_retention', 'save_retention', 'keep_document', 'destroy', 'claim_deletion', 'finish_deletion', 'run_retention', 'all_files'))
      or (p.pronamespace = 'core'::regnamespace and p.proname in ('claim_backup', 'finish_backup', 'request_backup', 'list_backups')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
revoke all on function private.document_due, private.can_destroy from public, anon, authenticated;
