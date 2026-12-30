-- Central document registry. Files are stored by the backend; the database holds their identity,
-- versions, checksum and storage key, and decides who can read or change them.

-- These tables were open to every member of the company. They are now reached through the functions below.
revoke all on all tables in schema documents from anon, authenticated;

-- The right that opens each module's documents. General documents use documents.read and documents.manage.
create table documents.modules (
  code text primary key,
  read_permission text not null references iam.permissions(code),
  manage_permission text not null references iam.permissions(code)
);
alter table documents.modules enable row level security;
insert into documents.modules values
  ('GED', 'documents.read', 'documents.manage'),
  ('HR', 'hr.contract.read', 'hr.contract.manage'),
  ('PAYROLL', 'payroll.read', 'payroll.manage'),
  ('FINANCE', 'finance.read', 'finance.manage'),
  ('PROCUREMENT', 'procurement.read', 'procurement.manage'),
  ('CRM', 'crm.manage', 'crm.manage'),
  ('INVENTORY', 'inventory.manage', 'inventory.manage'),
  ('PROJECTS', 'projects.manage', 'projects.manage'),
  ('WORKFLOW', 'workflow.read', 'workflow.manage');

-- records.id is the document GUID. storage_path is its folder; each version has its own file in it.
alter table documents.records
  add column entity_id uuid not null,
  add column module_code text not null references documents.modules(code),
  add column title text not null check (trim(title) <> ''),
  add column classification text not null default 'internal' check (classification in ('internal', 'confidential')),
  add column current_version integer not null default 0,
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id);
create index on documents.records (tenant_id, entity_id, module_code, created_at desc);

alter table documents.document_versions
  add column file_name text not null,
  add column mime_type text not null,
  add column file_size bigint not null check (file_size > 0),
  add column storage_provider text not null,
  add column status text not null default 'pending' check (status in ('pending', 'stored', 'failed')),
  add column created_by uuid references auth.users(id) on delete set null,
  alter column checksum_sha256 set not null,
  add check (checksum_sha256 ~ '^[0-9a-f]{64}$');

create function documents.protect_identity() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.id, new.tenant_id, new.entity_id, new.module_code, new.storage_path)
    is distinct from (old.id, old.tenant_id, old.entity_id, old.module_code, old.storage_path) then
    raise exception 'L''identité d''un document ne peut pas changer.';
  end if;
  return new;
end $$;
create trigger protect_identity before update on documents.records for each row execute function documents.protect_identity();

create function documents.protect_version() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status = 'stored' or (to_jsonb(new) - 'status') <> (to_jsonb(old) - 'status') then
    raise exception 'Une version enregistrée ne peut pas être modifiée.';
  end if;
  return new;
end $$;
-- created_by is cleared when an account is deleted.
create trigger protect_version before update of id, tenant_id, document_id, version_number, storage_path, storage_provider,
  checksum_sha256, file_name, mime_type, file_size, status on documents.document_versions
  for each row execute function documents.protect_version();

-- Rights -------------------------------------------------------------------------------------

create function private.can_file(p_tenant uuid, p_actor uuid, p_entity uuid, p_module text, p_manage boolean) returns boolean
language sql stable set search_path = '' as $$
  select exists (select 1 from documents.modules m where m.code = p_module
    and private.has_permission(p_tenant, p_actor, case when p_manage then m.manage_permission else m.read_permission end, p_entity))
$$;

-- A confidential document is only for those who manage the module's documents, and for the person who added it.
create function private.can_read_document(p_actor uuid, d documents.records) returns boolean
language sql stable set search_path = '' as $$
  select private.can_file(d.tenant_id, p_actor, d.entity_id, d.module_code, true)
    or (private.can_file(d.tenant_id, p_actor, d.entity_id, d.module_code, false)
      and (d.classification = 'internal' or d.uploaded_by = p_actor))
$$;

create function private.require_document_manager(p_tenant uuid, p_actor uuid, p_entity uuid, p_module text) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.can_file(p_tenant, p_actor, p_entity, p_module, true) or not private.tenant_has_feature(p_tenant, 'documents') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

-- Locks a document the caller can change. One they cannot read looks like one that does not exist.
create function private.lock_document_record(p_tenant uuid, p_actor uuid, p_id uuid) returns documents.records
language plpgsql set search_path = '' as $$
declare d documents.records;
begin
  select * into d from documents.records where tenant_id = p_tenant and id = p_id for update;
  if d.id is null or not private.can_read_document(p_actor, d) then
    raise exception 'Document introuvable.' using errcode = 'P0002';
  end if;
  perform private.require_document_manager(p_tenant, p_actor, d.entity_id, d.module_code);
  return d;
end $$;

-- Operations ---------------------------------------------------------------------------------

create function private.new_document(p_tenant uuid, p_actor uuid, p_entity uuid, p_module text, p_title text, p_classification text, p_file_name text)
returns documents.records language plpgsql set search_path = '' as $$
declare v_id uuid := gen_random_uuid(); d documents.records;
begin
  insert into documents.records (id, tenant_id, entity_id, module_code, title, classification, file_name, storage_path, uploaded_by)
  values (v_id, p_tenant, p_entity, p_module, p_title, p_classification, p_file_name,
    p_tenant || '/' || p_entity || '/' || p_module || '/' || v_id, p_actor) returning * into d;
  return d;
end $$;

-- Reserves a version, before the file is sent to storage. It becomes visible once the upload is confirmed.
create function private.reserve_version(d documents.records, p_actor uuid, p_file_name text, p_mime_type text, p_extension text,
  p_file_size bigint, p_checksum text, p_provider text) returns jsonb
language plpgsql set search_path = '' as $$
declare v documents.document_versions; v_number integer;
begin
  if exists (select 1 from documents.document_versions where document_id = d.id and version_number = d.current_version and checksum_sha256 = p_checksum) then
    raise exception 'Ce fichier est identique à la version actuelle.';
  end if;
  select coalesce(max(version_number), 0) + 1 into v_number from documents.document_versions where document_id = d.id;
  insert into documents.document_versions (tenant_id, document_id, version_number, storage_path, checksum_sha256, file_name, mime_type, file_size, storage_provider, created_by)
  values (d.tenant_id, d.id, v_number, d.storage_path || '/version-' || lpad(v_number::text, greatest(6, length(v_number::text)), '0') || '.' || p_extension,
    p_checksum, p_file_name, p_mime_type, p_file_size, p_provider, p_actor) returning * into v;
  return jsonb_build_object('id', d.id, 'version_id', v.id, 'version', v.version_number, 'storage_key', v.storage_path);
end $$;

create function documents.begin_upload(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_module text, p_title text, p_classification text,
  p_file_name text, p_mime_type text, p_extension text, p_file_size bigint, p_checksum text, p_provider text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare d documents.records;
begin
  if p_id is null then
    perform private.require_document_manager(p_tenant, p_actor, p_entity, p_module);
    if not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity and is_active) then
      raise exception 'Société introuvable ou inactive.' using errcode = 'P0002';
    end if;
    d := private.new_document(p_tenant, p_actor, p_entity, p_module, p_title, p_classification, p_file_name);
  else
    d := private.lock_document_record(p_tenant, p_actor, p_id);
    if d.status = 'archived' then raise exception 'Ce document est archivé.'; end if;
  end if;
  return private.reserve_version(d, p_actor, p_file_name, p_mime_type, p_extension, p_file_size, p_checksum, p_provider);
end $$;

create function documents.finish_upload(p_tenant uuid, p_actor uuid, p_version_id uuid, p_stored boolean) returns void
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
      file_size = v.file_size, checksum_sha256 = v.checksum_sha256, updated_at = now() where id = d.id;
  end if;
  perform private.log(p_tenant, p_actor, 'document.uploaded', 'document', d.id, jsonb_build_object('name', d.title, 'version', v.version_number));
end $$;

create function documents.list(p_tenant uuid, p_actor uuid, p_entity uuid, p_module text, p_search text, p_archived boolean, p_offset int, p_limit int) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.updated_at desc, x.id), '[]') from (
    select d.id, d.entity_id, d.module_code as module, d.title, d.file_name, d.mime_type, d.file_size, d.classification, d.current_version,
      d.status = 'archived' as archived, d.created_at, d.updated_at,
      private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true) as can_manage
    from documents.records d
    where d.tenant_id = p_tenant and d.current_version > 0 and (d.status = 'archived') = p_archived
      and (p_entity is null or d.entity_id = p_entity) and (p_module is null or d.module_code = p_module)
      and (p_search = '' or strpos(lower(d.title || ' ' || d.file_name), lower(p_search)) > 0)
      and private.can_read_document(p_actor, d)
    order by d.updated_at desc, d.id offset p_offset limit p_limit) x
$$;

-- Where the caller can read and add documents.
create function documents.list_modules(p_tenant uuid, p_actor uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('entity_id', e.id, 'module', m.code,
    'can_manage', e.is_active and private.can_file(p_tenant, p_actor, e.id, m.code, true)) order by e.code, m.code), '[]')
  from core.entities e cross join documents.modules m
  where e.tenant_id = p_tenant and (private.can_file(p_tenant, p_actor, e.id, m.code, false) or private.can_file(p_tenant, p_actor, e.id, m.code, true))
$$;

create function documents.get(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare d documents.records;
begin
  select * into d from documents.records where tenant_id = p_tenant and id = p_id and current_version > 0;
  if d.id is null or not private.can_read_document(p_actor, d) then raise exception 'Document introuvable.' using errcode = 'P0002'; end if;
  return jsonb_build_object('id', d.id, 'entity_id', d.entity_id, 'module', d.module_code, 'title', d.title, 'classification', d.classification,
    'archived', d.status = 'archived', 'current_version', d.current_version, 'created_at', d.created_at,
    'can_manage', private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true),
    'versions', (select jsonb_agg(jsonb_build_object('version', v.version_number, 'file_name', v.file_name, 'mime_type', v.mime_type,
        'file_size', v.file_size, 'checksum_sha256', v.checksum_sha256, 'created_at', v.created_at, 'created_by', u.email) order by v.version_number desc)
      from documents.document_versions v left join auth.users u on u.id = v.created_by where v.document_id = d.id and v.status = 'stored'));
end $$;

-- For the backend only: the storage key must not be sent to users.
create function private.open_document(p_actor uuid, d documents.records, p_version integer) returns jsonb
language plpgsql set search_path = '' as $$
declare v documents.document_versions;
begin
  select * into v from documents.document_versions where document_id = d.id and version_number = coalesce(p_version, d.current_version) and status = 'stored';
  if v.id is null then raise exception 'Fichier introuvable.' using errcode = 'P0002'; end if;
  perform private.log(d.tenant_id, p_actor, 'document.downloaded', 'document', d.id, jsonb_build_object('name', d.title, 'version', v.version_number));
  return jsonb_build_object('storage_key', v.storage_path, 'provider', v.storage_provider, 'checksum', v.checksum_sha256,
    'file_name', v.file_name, 'mime_type', v.mime_type);
end $$;

create function documents.open_version(p_tenant uuid, p_actor uuid, p_id uuid, p_version integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare d documents.records;
begin
  select * into d from documents.records where tenant_id = p_tenant and id = p_id;
  if d.id is null or not private.can_read_document(p_actor, d) then raise exception 'Document introuvable.' using errcode = 'P0002'; end if;
  return private.open_document(p_actor, d, p_version);
end $$;

create function documents.update_record(p_tenant uuid, p_actor uuid, p_id uuid, p_title text, p_classification text, p_archived boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id);
begin
  update documents.records set title = p_title, classification = p_classification, updated_at = now(),
    status = case when p_archived then 'archived' when d.status = 'archived' then 'uploaded' else d.status end::documents.document_status where id = p_id;
  perform private.log(p_tenant, p_actor, case when p_archived and d.status <> 'archived' then 'document.archived'
    when not p_archived and d.status = 'archived' then 'document.restored' else 'document.updated' end, 'document', p_id,
    jsonb_build_object('name', p_title, 'classification', p_classification));
end $$;

-- For the integrity check: every version, with those whose upload did not finish.
create function documents.list_versions(p_tenant uuid, p_actor uuid, p_offset int, p_limit int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'tenant.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.id), '[]') from (
    select v.id, v.document_id, d.title, v.version_number as version, v.storage_path as storage_key, v.storage_provider as provider,
      v.checksum_sha256 as checksum, v.status from documents.document_versions v join documents.records d on d.id = v.document_id
    where v.tenant_id = p_tenant and (v.status <> 'pending' or v.created_at < now() - interval '1 hour')
    order by v.id offset p_offset limit p_limit) x);
end $$;

revoke all on all functions in schema documents from public, anon, authenticated;
grant usage on schema documents to service_role;
grant execute on all functions in schema documents to service_role;
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'private'::regnamespace
    and proname in ('can_file', 'can_read_document', 'new_document', 'reserve_version', 'open_document', 'require_document_manager', 'lock_document_record') loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
