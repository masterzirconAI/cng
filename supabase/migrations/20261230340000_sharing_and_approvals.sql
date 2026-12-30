-- Working on a document with others: guests who read it through a link, colleagues who read it, comment on it
-- or approve it. Commenting, asking for an approval and giving one need a licence, assigned person by person.

-- Licences by person -------------------------------------------------------------------------

create table licensing.addons (
  code text primary key,
  name text not null,
  description text not null
);
insert into licensing.addons values ('document_collaboration', 'Validation et commentaires de documents', 'Commenter un document, demander sa validation et le valider.');

create table licensing.tenant_addons (
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  addon_code text not null references licensing.addons(code),
  seats integer not null check (seats >= 0),
  primary key (tenant_id, addon_code)
);
create table licensing.addon_members (
  tenant_id uuid not null,
  addon_code text not null,
  user_id uuid not null,
  assigned_by uuid references auth.users(id) on delete set null,
  assigned_at timestamptz not null default now(),
  primary key (tenant_id, addon_code, user_id),
  foreign key (tenant_id, addon_code) references licensing.tenant_addons (tenant_id, addon_code) on delete cascade,
  foreign key (tenant_id, user_id) references iam.tenant_memberships (tenant_id, user_id) on delete cascade
);
create index idx_addon_members_code on licensing.addon_members (addon_code);
create index idx_addon_members_user on licensing.addon_members (tenant_id, user_id);
create index idx_addon_members_author on licensing.addon_members (assigned_by);
create index idx_tenant_addons_code on licensing.tenant_addons (addon_code);

create function private.has_addon(p_tenant uuid, p_user uuid, p_code text) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.tenant_has_feature(p_tenant, 'documents') and private.is_active_member(p_tenant, p_user)
    and exists (select 1 from licensing.addon_members where tenant_id = p_tenant and addon_code = p_code and user_id = p_user)
$$;

-- Someone who leaves the company gives their licence back.
create function private.release_licences() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from licensing.addon_members where tenant_id = new.tenant_id and user_id = new.user_id;
  return null;
end $$;
create trigger release_licences after update of status on iam.tenant_memberships for each row
  when (new.status in ('suspended', 'revoked')) execute function private.release_licences();

create function licensing.set_seats(p_tenant uuid, p_actor uuid, p_code text, p_seats int) returns void
language plpgsql security definer set search_path = '' as $$
declare v_used int; v_name text;
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  perform 1 from platform.tenants where id = p_tenant for update;
  if not found then raise exception 'Entreprise introuvable.' using errcode = 'P0002'; end if;
  select name into v_name from licensing.addons where code = p_code;
  if v_name is null then raise exception 'Licence introuvable.' using errcode = 'P0002'; end if;
  select count(*) into v_used from licensing.addon_members where tenant_id = p_tenant and addon_code = p_code;
  if p_seats < v_used then raise exception '% licences sont déjà attribuées. L''entreprise doit d''abord en retirer.', v_used; end if;
  insert into licensing.tenant_addons values (p_tenant, p_code, p_seats) on conflict (tenant_id, addon_code) do update set seats = excluded.seats;
  perform private.log(p_tenant, p_actor, 'licence.seats', 'licence', null, jsonb_build_object('name', v_name, 'seats', p_seats));
end $$;

create function licensing.list_addons(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_operator(p_actor) and not private.has_permission(p_tenant, p_actor, 'users.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'description', a.description, 'seats', coalesce(t.seats, 0),
      'user_ids', (select coalesce(jsonb_agg(user_id), '[]') from licensing.addon_members m where m.tenant_id = p_tenant and m.addon_code = a.code)) order by a.name), '[]')
    from licensing.addons a left join licensing.tenant_addons t on t.addon_code = a.code and t.tenant_id = p_tenant);
end $$;

create function licensing.assign_addon(p_tenant uuid, p_actor uuid, p_code text, p_user uuid, p_assigned boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_seats int;
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  if private.is_api_key(p_user) or not exists (select 1 from iam.tenant_memberships where tenant_id = p_tenant and user_id = p_user) then
    raise exception 'Membre introuvable.' using errcode = 'P0002';
  end if;
  if p_assigned then
    if not exists (select 1 from iam.tenant_memberships where tenant_id = p_tenant and user_id = p_user and status in ('active', 'invited')) then raise exception 'Cette personne n''a plus accès à l''entreprise.'; end if;
    select seats into v_seats from licensing.tenant_addons where tenant_id = p_tenant and addon_code = p_code;
    if exists (select 1 from licensing.addon_members where tenant_id = p_tenant and addon_code = p_code and user_id = p_user) then return; end if;
    if (select count(*) from licensing.addon_members where tenant_id = p_tenant and addon_code = p_code) >= coalesce(v_seats, 0) then
      raise exception 'Toutes les licences sont attribuées. Demandez-en d''autres à CNG.';
    end if;
    insert into licensing.addon_members (tenant_id, addon_code, user_id, assigned_by) values (p_tenant, p_code, p_user, p_actor);
  else
    delete from licensing.addon_members where tenant_id = p_tenant and addon_code = p_code and user_id = p_user;
    if not found then return; end if;
  end if;
  perform private.log(p_tenant, p_actor, case when p_assigned then 'licence.assigned' else 'licence.removed' end, 'licence', p_user,
    jsonb_build_object('name', (select name from licensing.addons where code = p_code), 'email', private.email_of(p_user)));
end $$;

-- Notifications that open one document ---------------------------------------------------------

alter table core.notifications add column target_id uuid;  -- what the link opens in that screen

drop function private.notify(uuid, uuid, text, text, text, text);
create function private.notify(p_tenant uuid, p_user uuid, p_tab text, p_title text, p_detail text, p_key text default null, p_target uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_user is null or not private.is_active_member(p_tenant, p_user) or private.is_api_key(p_user) then return; end if;
  insert into core.notifications (tenant_id, user_id, tab, title, detail, reminder_key, target_id, email_status)
  values (p_tenant, p_user, p_tab, p_title, p_detail, p_key, p_target,
    case when (select email from core.notification_settings where user_id = p_user) is false then 'off' else 'pending' end)
  on conflict (tenant_id, user_id, reminder_key) do nothing;
end $$;

create or replace function core.list_notifications(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('email', coalesce((select email from core.notification_settings where user_id = p_actor), true),
    'unread', (select count(*) from core.notifications where tenant_id = p_tenant and user_id = p_actor and read_at is null),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'tab', tab, 'target_id', target_id, 'title', title, 'detail', detail, 'created_at', created_at, 'read', read_at is not null) order by id desc), '[]')
      from (select * from core.notifications where tenant_id = p_tenant and user_id = p_actor order by id desc limit 100) x));
end $$;

create or replace function core.claim_email(p_delay_minutes int default 5) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_user uuid; v_ids bigint[];
begin
  select n.user_id into v_user from core.notifications n
  where n.email_status = 'pending' and n.read_at is null and n.email_next_at <= now()
    and n.created_at between now() - interval '2 days' and now() - make_interval(mins => p_delay_minutes) and private.is_active_member(n.tenant_id, n.user_id)
  order by n.email_next_at limit 1 for update skip locked;
  if v_user is null then return null; end if;
  with taken as (
    select id from core.notifications where user_id = v_user and email_status = 'pending' and read_at is null and email_next_at <= now()
      and created_at > now() - interval '2 days' and private.is_active_member(tenant_id, user_id) order by id limit 50 for update skip locked
  ), marked as (
    update core.notifications n set email_attempts = n.email_attempts + 1, email_next_at = now() + make_interval(mins => 10 * (n.email_attempts + 1))
    from taken where n.id = taken.id returning n.id
  ) select array_agg(id) into v_ids from marked;
  return jsonb_build_object('ids', v_ids, 'email', (select email from auth.users where id = v_user),
    'items', (select jsonb_agg(jsonb_build_object('company', t.legal_name, 'tenant_id', n.tenant_id, 'tab', n.tab, 'target_id', n.target_id, 'title', n.title, 'detail', n.detail) order by t.legal_name, n.id)
      from core.notifications n join platform.tenants t on t.id = n.tenant_id where n.id = any (v_ids)));
end $$;

-- Colleagues ---------------------------------------------------------------------------------

create table documents.reader_grants (
  tenant_id uuid not null,
  document_id uuid not null,
  user_id uuid not null,
  can_edit boolean not null default false,  -- may add a version; the rest stays with those who manage the document
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (document_id, user_id),
  foreign key (tenant_id, document_id) references documents.records (tenant_id, id) on delete cascade,
  foreign key (tenant_id, user_id) references iam.tenant_memberships (tenant_id, user_id) on delete cascade
);
create index idx_reader_grants_document on documents.reader_grants (tenant_id, document_id);
create index idx_reader_grants_user on documents.reader_grants (tenant_id, user_id);
create index idx_reader_grants_author on documents.reader_grants (granted_by);

create table documents.comments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  document_id uuid not null,
  version_number integer not null,
  author_id uuid references auth.users(id) on delete set null,
  body text not null check (trim(body) <> ''),
  created_at timestamptz not null default now(),
  foreign key (tenant_id, document_id) references documents.records (tenant_id, id) on delete cascade
);
create index idx_document_comments on documents.comments (tenant_id, document_id, created_at);
create index idx_document_comments_author on documents.comments (author_id);

create table documents.approvals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  document_id uuid not null,
  version_number integer not null,         -- an approval is about one version, not about those that follow
  requested_by uuid references auth.users(id) on delete set null,
  approver_id uuid not null references auth.users(id) on delete cascade,
  message text not null default '',
  due_on date,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  comment text not null default '',
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  foreign key (tenant_id, document_id) references documents.records (tenant_id, id) on delete cascade
);
create unique index idx_document_approval_once on documents.approvals (document_id, version_number, approver_id) where status = 'pending';
create index idx_document_approvals on documents.approvals (tenant_id, document_id);
create index idx_document_approvals_approver on documents.approvals (approver_id, status);
create index idx_document_approvals_author on documents.approvals (requested_by);

create or replace function private.can_read_document(p_actor uuid, d documents.records) returns boolean
language sql stable set search_path = '' as $$
  select private.can_file(d.tenant_id, p_actor, d.entity_id, d.module_code, true)
    or (private.can_file(d.tenant_id, p_actor, d.entity_id, d.module_code, false)
      and (d.classification = 'internal' or d.uploaded_by = p_actor))
    -- Given to this person by someone who manages the document.
    or (private.is_active_member(d.tenant_id, p_actor) and exists (select 1 from documents.reader_grants g where g.document_id = d.id and g.user_id = p_actor))
$$;

create function private.can_edit_document(p_actor uuid, d documents.records) returns boolean
language sql stable set search_path = '' as $$
  select private.tenant_has_feature(d.tenant_id, 'documents') and (private.can_file(d.tenant_id, p_actor, d.entity_id, d.module_code, true)
    or (private.is_active_member(d.tenant_id, p_actor) and exists (select 1 from documents.reader_grants g where g.document_id = d.id and g.user_id = p_actor and g.can_edit)))
$$;

create or replace function documents.begin_upload(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_module text, p_title text, p_classification text,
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
    d := private.readable_document(p_tenant, p_actor, p_id);
    select * into d from documents.records where id = p_id for update;
    if not private.can_edit_document(p_actor, d) then raise exception 'not_authorized' using errcode = '42501'; end if;
    if d.status = 'archived' then raise exception 'Ce document est archivé.'; end if;
  end if;
  return private.reserve_version(d, p_actor, p_file_name, p_mime_type, p_extension, p_file_size, p_checksum, p_provider);
end $$;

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
  -- A colleague changed it: those who shared it with them are told.
  if v.version_number > 1 then
    perform private.notify(p_tenant, g.granted_by, 'documents', 'Nouvelle version : ' || d.title, 'Par ' || private.email_of(p_actor), null, d.id)
    from documents.reader_grants g where g.document_id = d.id and g.user_id = p_actor and g.can_edit and g.granted_by is distinct from p_actor;
  end if;
  perform private.log(p_tenant, p_actor, 'document.uploaded', 'document', d.id, jsonb_build_object('name', d.title, 'version', v.version_number));
end $$;

create or replace function documents.list(p_tenant uuid, p_actor uuid, p_entity uuid, p_module text, p_search text, p_archived boolean, p_to_review boolean, p_offset int, p_limit int) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.updated_at desc, x.id), '[]') from (
    select d.id, d.entity_id, d.module_code as module, d.title, d.file_name, d.mime_type, d.file_size, d.classification, d.current_version,
      d.status = 'archived' as archived, d.created_at, d.updated_at,
      private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true) as can_manage, private.can_edit_document(p_actor, d) as can_edit, j.status as reading, j.review_status
    from documents.records d left join documents.ocr_jobs j on j.document_id = d.id and j.status <> 'skipped'
    where d.tenant_id = p_tenant and d.current_version > 0 and (d.status = 'archived') = p_archived
      and (p_entity is null or d.entity_id = p_entity) and (p_module is null or d.module_code = p_module)
      and (p_search = '' or strpos(lower(d.title || ' ' || d.file_name), lower(p_search)) > 0
        or to_tsvector('simple', coalesce(d.ocr_text, '')) @@ plainto_tsquery('simple', p_search))
      and (not p_to_review or j.review_status = 'to_review')
      and private.can_read_document(p_actor, d)
    order by d.updated_at desc, d.id offset p_offset limit p_limit) x
$$;

create or replace function documents.get(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare d documents.records;
begin
  select * into d from documents.records where tenant_id = p_tenant and id = p_id and current_version > 0;
  if d.id is null or not private.can_read_document(p_actor, d) then raise exception 'Document introuvable.' using errcode = 'P0002'; end if;
  return jsonb_build_object('id', d.id, 'entity_id', d.entity_id, 'module', d.module_code, 'title', d.title, 'classification', d.classification,
    'archived', d.status = 'archived', 'current_version', d.current_version, 'created_at', d.created_at,
    'can_manage', private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true), 'can_edit', private.can_edit_document(p_actor, d),
    'versions', (select jsonb_agg(jsonb_build_object('version', v.version_number, 'file_name', v.file_name, 'mime_type', v.mime_type,
        'file_size', v.file_size, 'checksum_sha256', v.checksum_sha256, 'created_at', v.created_at, 'created_by', u.email) order by v.version_number desc)
      from documents.document_versions v left join auth.users u on u.id = v.created_by where v.document_id = d.id and v.status = 'stored'));
end $$;

create function private.readable_document(p_tenant uuid, p_actor uuid, p_id uuid) returns documents.records
language plpgsql stable set search_path = '' as $$
declare d documents.records;
begin
  select * into d from documents.records where tenant_id = p_tenant and id = p_id and current_version > 0;
  if d.id is null or not private.can_read_document(p_actor, d) then raise exception 'Document introuvable.' using errcode = 'P0002'; end if;
  return d;
end $$;

create function private.require_collaboration(p_tenant uuid, p_actor uuid) returns void language plpgsql stable set search_path = '' as $$
begin
  if not private.has_addon(p_tenant, p_actor, 'document_collaboration') then
    raise exception 'Il faut la licence « Validation et commentaires de documents ». Demandez-la à votre administrateur.';
  end if;
end $$;

create function documents.get_collaboration(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id); v_manage boolean; v_licensed boolean := private.has_addon(p_tenant, p_actor, 'document_collaboration');
begin
  v_manage := private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true) and private.tenant_has_feature(p_tenant, 'documents') and d.status <> 'archived';
  return jsonb_build_object('licensed', v_licensed, 'can_share', v_manage,
    'comments', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'version', c.version_number, 'author', private.email_of(c.author_id), 'own', c.author_id is not distinct from p_actor,
        'body', c.body, 'created_at', c.created_at) order by c.created_at), '[]') from documents.comments c where c.document_id = d.id),
    'approvals', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'version', a.version_number, 'requested_by', private.email_of(a.requested_by), 'approver', private.email_of(a.approver_id),
        'message', a.message, 'due_on', a.due_on, 'status', a.status, 'comment', a.comment, 'created_at', a.created_at, 'decided_at', a.decided_at,
        'can_decide', a.status = 'pending' and a.approver_id = p_actor and v_licensed and a.version_number = d.current_version,
        'can_cancel', a.status = 'pending' and (a.requested_by is not distinct from p_actor or v_manage)) order by a.created_at desc), '[]') from documents.approvals a where a.document_id = d.id),
    'readers', case when v_manage then (select coalesce(jsonb_agg(jsonb_build_object('user_id', g.user_id, 'email', private.email_of(g.user_id), 'can_edit', g.can_edit) order by private.email_of(g.user_id)), '[]')
      from documents.reader_grants g where g.document_id = d.id) else '[]' end,
    'people', case when v_manage or v_licensed then (select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', private.email_of(m.user_id),
        'licensed', private.has_addon(p_tenant, m.user_id, 'document_collaboration'), 'can_read', private.can_read_document(m.user_id, d)) order by private.email_of(m.user_id)), '[]')
      from iam.tenant_memberships m where m.tenant_id = p_tenant and m.status = 'active' and m.user_id <> p_actor and not private.is_api_key(m.user_id)) else '[]' end,
    'guests', case when v_manage then (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'email', s.guest_email, 'version', s.version_number, 'can_download', s.can_download, 'has_code', s.code_hash is not null,
        'created_by', private.email_of(s.created_by), 'created_at', s.created_at, 'expires_at', s.expires_at, 'openings', s.openings, 'last_opened_at', s.last_opened_at,
        'status', case when s.revoked_at is not null then 'revoked' when s.expires_at <= now() then 'expired' when s.wrong_codes >= 5 then 'locked' else 'active' end) order by s.created_at desc), '[]')
      from documents.guest_links s where s.document_id = d.id) else '[]' end,
    'guest_rules', jsonb_build_object('enabled', private.setting_on(p_tenant, 'sharing.guests') and (d.classification = 'internal' or private.setting_on(p_tenant, 'sharing.confidential')),
      'max_days', private.setting_number(p_tenant, 'sharing.max_days'), 'code_required', private.setting_on(p_tenant, 'sharing.code'), 'download', private.setting_on(p_tenant, 'sharing.download')));
end $$;

-- p_access: 'read', 'edit', or null to take it back.
create function documents.set_reader(p_tenant uuid, p_actor uuid, p_id uuid, p_user uuid, p_access text) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id); v_old boolean; v_edit boolean := p_access = 'edit';
begin
  select can_edit into v_old from documents.reader_grants where document_id = p_id and user_id = p_user;
  if p_access is not null then
    if d.current_version = 0 or d.status = 'archived' then raise exception 'Ce document est archivé.'; end if;
    if p_user = p_actor or not private.is_active_member(p_tenant, p_user) or private.is_api_key(p_user) then raise exception 'Membre introuvable.' using errcode = 'P0002'; end if;
    if v_old is not distinct from v_edit then return; end if;
    insert into documents.reader_grants (tenant_id, document_id, user_id, can_edit, granted_by) values (p_tenant, p_id, p_user, v_edit, p_actor)
    on conflict (document_id, user_id) do update set can_edit = excluded.can_edit, granted_by = excluded.granted_by;
    perform private.notify(p_tenant, p_user, 'documents', case when v_edit then 'Document partagé pour modification : ' else 'Document partagé pour consultation : ' end || d.title,
      'Par ' || private.email_of(p_actor), null, p_id);
  else
    if v_old is null then return; end if;
    delete from documents.reader_grants where document_id = p_id and user_id = p_user;
    -- Without the document, they cannot answer.
    if not private.can_read_document(p_user, d) then
      update documents.approvals set status = 'cancelled', decided_at = now() where document_id = p_id and approver_id = p_user and status = 'pending';
    end if;
  end if;
  perform private.log(p_tenant, p_actor, case when p_access is null then 'document.reader_removed' else 'document.reader_added' end, 'document', p_id,
    jsonb_build_object('name', d.title, 'email', private.email_of(p_user), 'edit', v_edit));
end $$;

create function documents.add_comment(p_tenant uuid, p_actor uuid, p_id uuid, p_body text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id); v_id uuid; v_people uuid[];
begin
  perform private.require_collaboration(p_tenant, p_actor);
  if d.status = 'archived' then raise exception 'Ce document est archivé.'; end if;
  insert into documents.comments (tenant_id, document_id, version_number, author_id, body) values (p_tenant, p_id, d.current_version, p_actor, p_body) returning id into v_id;
  -- The person who added the document, and those who already take part.
  select array_agg(distinct x) into v_people from (select d.uploaded_by as x union select author_id from documents.comments where document_id = p_id
    union select unnest(array[requested_by, approver_id]) from documents.approvals where document_id = p_id and status = 'pending') p where x is not null and x <> p_actor;
  perform private.notify(p_tenant, u, 'documents', 'Nouveau commentaire : ' || d.title, 'De ' || private.email_of(p_actor), null, p_id) from unnest(v_people) u where private.can_read_document(u, d);
  perform private.log(p_tenant, p_actor, 'document.commented', 'document', p_id, jsonb_build_object('name', d.title));
  return v_id;
end $$;

create function documents.delete_comment(p_tenant uuid, p_actor uuid, p_id uuid, p_comment uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id);
begin
  delete from documents.comments where document_id = p_id and id = p_comment and author_id = p_actor;
  if not found then raise exception 'Commentaire introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'document.comment_deleted', 'document', p_id, jsonb_build_object('name', d.title));
end $$;

create function documents.request_approval(p_tenant uuid, p_actor uuid, p_id uuid, p_approvers uuid[], p_message text, p_due_on date) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id); v_user uuid; v_manage boolean;
begin
  perform private.require_collaboration(p_tenant, p_actor);
  if d.status = 'archived' then raise exception 'Ce document est archivé.'; end if;
  if p_due_on < billing.today() then raise exception 'La date limite est passée.'; end if;
  v_manage := private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true);
  foreach v_user in array p_approvers loop
    if v_user = p_actor then raise exception 'Demandez la validation à une autre personne.'; end if;
    if not private.is_active_member(p_tenant, v_user) then raise exception 'Membre introuvable.' using errcode = 'P0002'; end if;
    if not private.has_addon(p_tenant, v_user, 'document_collaboration') then raise exception '% n''a pas la licence pour valider un document.', private.email_of(v_user); end if;
    if not private.can_read_document(v_user, d) then
      -- Only those who manage a document can open it to someone else.
      if not v_manage then raise exception '% n''a pas accès à ce document.', private.email_of(v_user); end if;
      insert into documents.reader_grants (tenant_id, document_id, user_id, granted_by) values (p_tenant, p_id, v_user, p_actor) on conflict do nothing;
    end if;
    insert into documents.approvals (tenant_id, document_id, version_number, requested_by, approver_id, message, due_on)
    values (p_tenant, p_id, d.current_version, p_actor, v_user, p_message, p_due_on) on conflict do nothing;
    if not found then raise exception '% doit déjà répondre pour cette version.', private.email_of(v_user); end if;
    perform private.notify(p_tenant, v_user, 'documents', 'Document à valider : ' || d.title,
      concat_ws('. ', 'Demandé par ' || private.email_of(p_actor), 'Avant le ' || private.day(p_due_on), nullif(p_message, '')), null, p_id);
  end loop;
  perform private.log(p_tenant, p_actor, 'document.approval_requested', 'document', p_id, jsonb_build_object('name', d.title, 'version', d.current_version,
    'approvers', (select jsonb_agg(private.email_of(u)) from unnest(p_approvers) u)));
end $$;

create function documents.decide_approval(p_tenant uuid, p_actor uuid, p_id uuid, p_approval uuid, p_approved boolean, p_comment text) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id); a documents.approvals;
begin
  perform private.require_collaboration(p_tenant, p_actor);
  select * into d from documents.records where id = p_id for update;
  select * into a from documents.approvals where document_id = p_id and id = p_approval and approver_id = p_actor for update;
  if a.id is null then raise exception 'Demande introuvable.' using errcode = 'P0002'; end if;
  if a.status <> 'pending' then raise exception 'Cette demande n''est plus en attente.'; end if;
  if a.version_number <> d.current_version then raise exception 'Ce document a une nouvelle version. Il faut une nouvelle demande.'; end if;
  perform private.check_comment(p_approved, p_comment);
  update documents.approvals set status = case when p_approved then 'approved' else 'rejected' end, comment = p_comment, decided_at = now() where id = a.id;
  perform private.notify(p_tenant, a.requested_by, 'documents', case when p_approved then 'Document validé : ' else 'Document refusé : ' end || d.title,
    concat_ws('. ', 'Par ' || private.email_of(p_actor), nullif(p_comment, '')), null, p_id);
  perform private.log(p_tenant, p_actor, case when p_approved then 'document.approved' else 'document.rejected' end, 'document', p_id, jsonb_build_object('name', d.title, 'version', a.version_number));
end $$;

create function documents.cancel_approval(p_tenant uuid, p_actor uuid, p_id uuid, p_approval uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id);
begin
  update documents.approvals set status = 'cancelled', decided_at = now() where document_id = p_id and id = p_approval and status = 'pending'
    and (requested_by = p_actor or private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true));
  if not found then raise exception 'Demande introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'document.approval_cancelled', 'document', p_id, jsonb_build_object('name', d.title));
end $$;

-- Guests -------------------------------------------------------------------------------------

-- The link holds a random secret; only its hash is kept. It gives one version of one document, to read.
create table documents.guest_links (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  document_id uuid not null,
  version_number integer not null,
  guest_email text not null,
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  code_hash text,
  wrong_codes smallint not null default 0,
  can_download boolean not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  revoked_at timestamptz,
  openings integer not null default 0,
  last_opened_at timestamptz,
  foreign key (tenant_id, document_id) references documents.records (tenant_id, id) on delete cascade
);
create index idx_guest_links_document on documents.guest_links (tenant_id, document_id);
create index idx_guest_links_author on documents.guest_links (created_by);

create function documents.create_guest_link(p_tenant uuid, p_actor uuid, p_id uuid, p_email text, p_days int, p_can_download boolean, p_token_hash text, p_code_hash text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id); v_id uuid;
begin
  if d.status = 'archived' or d.current_version = 0 then raise exception 'Ce document est archivé.'; end if;
  if not private.setting_on(p_tenant, 'sharing.guests') then raise exception 'Votre entreprise n''autorise pas le partage avec des invités.'; end if;
  if d.classification = 'confidential' and not private.setting_on(p_tenant, 'sharing.confidential') then raise exception 'Un document confidentiel ne peut pas être partagé avec un invité.'; end if;
  if p_days > private.setting_number(p_tenant, 'sharing.max_days') then raise exception 'Un lien dure % jours au maximum.', private.setting(p_tenant, 'sharing.max_days'); end if;
  if p_code_hash is null and private.setting_on(p_tenant, 'sharing.code') then raise exception 'Votre entreprise exige un code en plus du lien.'; end if;
  if p_can_download and not private.setting_on(p_tenant, 'sharing.download') then raise exception 'Votre entreprise n''autorise pas le téléchargement par un invité.'; end if;
  if not p_can_download and d.mime_type not in ('application/pdf', 'image/png', 'image/jpeg') then
    raise exception 'Seuls un PDF ou une image se lisent à l''écran. Autorisez le téléchargement pour ce type de fichier.';
  end if;
  insert into documents.guest_links (tenant_id, document_id, version_number, guest_email, token_hash, code_hash, can_download, created_by, expires_at)
  values (p_tenant, p_id, d.current_version, p_email, p_token_hash, p_code_hash, p_can_download, p_actor, now() + make_interval(days => p_days)) returning id into v_id;
  perform private.log(p_tenant, p_actor, 'document.guest_added', 'document', p_id, jsonb_build_object('name', d.title, 'email', p_email, 'days', p_days, 'download', p_can_download));
  return v_id;
end $$;

create function documents.revoke_guest_link(p_tenant uuid, p_actor uuid, p_id uuid, p_link uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id); v_email text;
begin
  update documents.guest_links set revoked_at = now() where document_id = p_id and id = p_link and revoked_at is null returning guest_email into v_email;
  if not found then raise exception 'Lien introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'document.guest_removed', 'document', p_id, jsonb_build_object('name', d.title, 'email', v_email));
end $$;

-- For the backend only. The settings of the company are read again: turning guests off closes every link.
-- 'code' says what is missing; a wrong code counts, and the fifth closes the link.
create function documents.open_guest_link(p_token_hash text, p_code_hash text, p_purpose text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s documents.guest_links; d documents.records; v documents.document_versions;
begin
  select * into s from documents.guest_links where token_hash = p_token_hash for update;
  select * into d from documents.records where id = s.document_id;
  if s.id is null or s.revoked_at is not null or s.expires_at <= now() or s.wrong_codes >= 5 or d.status = 'archived'
    or not exists (select 1 from platform.tenants where id = s.tenant_id and status in ('trial', 'active')) or not private.setting_on(s.tenant_id, 'sharing.guests')
    or (d.classification = 'confidential' and not private.setting_on(s.tenant_id, 'sharing.confidential')) then
    return jsonb_build_object('status', 'closed');
  end if;
  if s.code_hash is not null and p_code_hash is distinct from s.code_hash then
    if p_code_hash is not null then update documents.guest_links set wrong_codes = wrong_codes + 1 where id = s.id; end if;
    return jsonb_build_object('status', case when p_code_hash is null then 'code_needed' when s.wrong_codes >= 4 then 'closed' else 'code_wrong' end);
  end if;
  if p_purpose = 'download' and not (s.can_download and private.setting_on(s.tenant_id, 'sharing.download')) then return jsonb_build_object('status', 'forbidden'); end if;
  select * into v from documents.document_versions where document_id = d.id and version_number = s.version_number and status = 'stored';
  if p_purpose in ('open', 'download') then
    update documents.guest_links set wrong_codes = 0, openings = openings + (p_purpose = 'open')::int, last_opened_at = now() where id = s.id;
    insert into audit.events (tenant_id, action, resource_type, resource_id, metadata)
    values (s.tenant_id, case p_purpose when 'open' then 'document.guest_opened' else 'document.guest_downloaded' end, 'document', d.id::text, jsonb_build_object('name', d.title, 'email', s.guest_email));
  end if;
  return jsonb_build_object('status', 'open', 'title', d.title, 'company', (select name from core.entities where id = d.entity_id), 'guest', s.guest_email, 'expires_at', s.expires_at,
    'can_download', s.can_download and private.setting_on(s.tenant_id, 'sharing.download'), 'link_id', s.id,
    'storage_key', v.storage_path, 'provider', v.storage_provider, 'checksum', v.checksum_sha256, 'file_name', v.file_name, 'mime_type', v.mime_type);
end $$;

do $$ declare t text; f regprocedure; begin
  foreach t in array array['licensing.addons', 'licensing.tenant_addons', 'licensing.addon_members', 'documents.reader_grants', 'documents.comments', 'documents.approvals', 'documents.guest_links'] loop
    execute format('alter table %s enable row level security', t);
    execute format('revoke all on %s from anon, authenticated', t);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace in ('licensing'::regnamespace, 'documents'::regnamespace) and p.proname in ('set_seats', 'list_addons', 'assign_addon',
      'get_collaboration', 'set_reader', 'add_comment', 'delete_comment', 'request_approval', 'decide_approval', 'cancel_approval', 'create_guest_link', 'revoke_guest_link', 'open_guest_link') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace
      and p.proname in ('has_addon', 'release_licences', 'readable_document', 'require_collaboration', 'can_edit_document', 'notify') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
