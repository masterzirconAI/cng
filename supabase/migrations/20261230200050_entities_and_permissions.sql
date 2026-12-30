-- Legal entities inside a company, several roles per member (for the whole company or for one entity),
-- custom roles, and permission checks based on iam.permissions.

-- Legal entities -----------------------------------------------------------------------------

create table core.entities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  code text not null check (code ~ '^[A-Z0-9][A-Z0-9_-]{0,19}$'),
  name text not null check (trim(name) <> ''),
  country_code char(2) not null default 'FR' check (country_code ~ '^[A-Z]{2}$'),
  currency_code char(3) not null default 'EUR' check (currency_code ~ '^[A-Z]{3}$'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, code),
  unique (tenant_id, id)
);
alter table core.entities enable row level security;  -- no policy: read and written through the backend only

-- Every company starts with one entity.
create function private.create_default_entity() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into core.entities (tenant_id, code, name, country_code, currency_code)
  values (new.id, '001', new.legal_name, new.country_code, new.currency_code);
  return new;
end $$;
create trigger cng_default_entity after insert on platform.tenants
  for each row execute function private.create_default_entity();
insert into core.entities (tenant_id, code, name, country_code, currency_code)
  select id, '001', legal_name, country_code, currency_code from platform.tenants;

-- Roles --------------------------------------------------------------------------------------

-- tenant_id is null for the roles provided by CNG, and set for the custom roles of a company.
alter table iam.roles add column tenant_id uuid references platform.tenants(id) on delete cascade;

drop policy roles_read on iam.roles;
create policy roles_read on iam.roles for select to authenticated
  using (tenant_id is null or private.is_tenant_member(tenant_id));
drop policy role_permissions_read on iam.role_permissions;
create policy role_permissions_read on iam.role_permissions for select to authenticated
  using (exists (select 1 from iam.roles r where r.id = role_id));

insert into iam.permissions (code, module, description) values
  ('entities.manage', 'core', 'Manage legal entities');
insert into iam.roles (code, name, description) values
  ('finance_manager', 'Finance manager', 'Direction financière'),
  ('procurement_manager', 'Procurement manager', 'Gestion des achats'),
  ('hr_user', 'HR user', 'Consultation RH'),
  ('ai_governance_admin', 'AI governance administrator', 'Gouvernance des agents IA');
insert into iam.role_permissions (role_id, permission_id)
  select r.id, p.id from iam.roles r join iam.permissions p on
    (r.code in ('tenant_admin', 'platform_admin') and p.code in ('entities.manage', 'audit.read'))
    or (r.code = 'finance_manager' and (p.code like 'finance.%' or p.code in ('tenant.read', 'procurement.read', 'procurement.approve')))
    or (r.code = 'procurement_manager' and (p.code like 'procurement.%' or p.code in ('tenant.read', 'inventory.manage')))
    or (r.code = 'hr_user' and p.code in ('tenant.read', 'hr.employee.read', 'hr.contract.read', 'hr.leave.request'))
    or (r.code = 'ai_governance_admin' and (p.code like 'ai.%' or p.code = 'tenant.read'))
  on conflict do nothing;

create table iam.member_roles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  membership_id uuid not null references iam.tenant_memberships(id) on delete cascade,
  role_id uuid not null references iam.roles(id) on delete restrict,
  entity_id uuid,  -- null: every entity of the company
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id) on delete cascade,
  unique nulls not distinct (membership_id, role_id, entity_id)
);
create index on iam.member_roles (role_id);
create index on iam.member_roles (tenant_id, entity_id);
alter table iam.member_roles enable row level security;  -- no policy: read and written through the backend only

insert into iam.member_roles (tenant_id, membership_id, role_id)
  select m.tenant_id, m.id, r.id from iam.tenant_memberships m join iam.roles r on r.code = m.role_code;
comment on column iam.tenant_memberships.role_code is 'Replaced by iam.member_roles. No longer read.';
comment on column iam.tenant_memberships.role_id is 'Replaced by iam.member_roles. No longer read.';

-- Checks -------------------------------------------------------------------------------------

create function private.member_permissions(p_tenant uuid, p_user uuid)
returns table (permission text, entity_id uuid) language sql stable security definer set search_path = '' as $$
  select distinct p.code, mr.entity_id
  from iam.tenant_memberships m
  join platform.tenants t on t.id = m.tenant_id and t.status in ('trial', 'active')
  join iam.member_roles mr on mr.membership_id = m.id
  join iam.role_permissions rp on rp.role_id = mr.role_id
  join iam.permissions p on p.id = rp.permission_id
  where m.tenant_id = p_tenant and m.user_id = p_user and m.status = 'active'
$$;

-- Without an entity: the permission must cover the whole company.
create function private.has_permission(p_tenant uuid, p_user uuid, p_permission text, p_entity uuid default null) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.member_permissions(p_tenant, p_user)
    where permission = p_permission and (entity_id is null or entity_id = p_entity))
$$;

-- For data shared by the entities, such as customers and products.
create function private.has_permission_somewhere(p_tenant uuid, p_user uuid, p_permission text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.member_permissions(p_tenant, p_user) where permission = p_permission)
$$;

-- The policies of the existing modules use roles: only a role covering the whole company counts there,
-- because these tables have no entity yet.
create or replace function private.has_tenant_role(p_tenant_id uuid, p_roles text[]) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from iam.tenant_memberships m join platform.tenants t on t.id = m.tenant_id
    join iam.member_roles mr on mr.membership_id = m.id and mr.entity_id is null
    join iam.roles r on r.id = mr.role_id
    where m.tenant_id = p_tenant_id and m.user_id = (select auth.uid())
      and m.status = 'active' and t.status in ('trial', 'active') and r.code = any (p_roles))
$$;

-- A package gives access while its subscription is running. all_modules covers every feature.
create function private.tenant_has_feature(p_tenant_id uuid, p_feature text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from licensing.subscriptions s join licensing.packages p on p.id = s.package_id
    where s.tenant_id = p_tenant_id and s.status in ('trialing', 'active') and s.starts_at <= now()
      and (s.ends_at is null or s.ends_at > now())
      and (p.feature_flags -> 'all_modules' = 'true' or p.feature_flags -> p_feature = 'true'))
$$;

create function private.is_operator(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from platform.pilot_operators where user_id = p_user and is_active)
$$;

-- Locks the company, then checks the caller: concurrent changes run one after the other.
create function private.lock_tenant(p_tenant uuid, p_actor uuid, p_permission text) returns void
language plpgsql set search_path = '' as $$
begin
  perform 1 from platform.tenants where id = p_tenant for update;
  if not found then raise exception 'Entreprise introuvable.' using errcode = 'P0002'; end if;
  if not private.is_operator(p_actor) and not private.has_permission(p_tenant, p_actor, p_permission) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

create function private.log(p_tenant uuid, p_actor uuid, p_action text, p_type text, p_id uuid, p_metadata jsonb default '{}')
returns void language sql set search_path = '' as $$
  insert into audit.events (tenant_id, actor_user_id, action, resource_type, resource_id, metadata)
  values (p_tenant, p_actor, p_action, p_type, p_id::text, p_metadata)
$$;

-- What the caller can see and do in a company: null when they have no access to it.
create function iam.access(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_all text[];
begin
  if not exists (select 1 from iam.tenant_memberships m join platform.tenants t on t.id = m.tenant_id
      where m.tenant_id = p_tenant and m.user_id = p_actor and m.status = 'active' and t.status in ('trial', 'active')) then
    return null;
  end if;
  select coalesce(array_agg(permission order by permission), '{}') into v_all
  from private.member_permissions(p_tenant, p_actor) where entity_id is null;
  return jsonb_build_object('permissions', v_all, 'entities', (
    select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'code', e.code, 'name', e.name, 'is_active', e.is_active,
      'permissions', x.permissions) order by e.code), '[]')
    from core.entities e cross join lateral (
      select coalesce(jsonb_agg(distinct permission), '[]') as permissions from private.member_permissions(p_tenant, p_actor)
      where entity_id is null or entity_id = e.id) x
    where e.tenant_id = p_tenant and x.permissions <> '[]'));
end $$;

-- Entities -----------------------------------------------------------------------------------

create function core.list_entities(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'entities.manage');
  return (select coalesce(jsonb_agg(to_jsonb(e) - 'tenant_id' order by e.code), '[]') from core.entities e where tenant_id = p_tenant);
end $$;

create function core.save_entity(p_tenant uuid, p_actor uuid, p_id uuid, p_code text, p_name text, p_country_code text, p_currency_code text, p_is_active boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id;
begin
  perform private.lock_tenant(p_tenant, p_actor, 'entities.manage');
  if exists (select 1 from core.entities where tenant_id = p_tenant and code = p_code and id is distinct from p_id) then
    raise exception 'Ce code est déjà utilisé.';
  end if;
  if not p_is_active and not exists (select 1 from core.entities where tenant_id = p_tenant and is_active and id is distinct from p_id) then
    raise exception 'Il faut garder au moins une société active.';
  end if;
  if p_id is null then
    insert into core.entities (tenant_id, code, name, country_code, currency_code, is_active)
    values (p_tenant, p_code, p_name, p_country_code, p_currency_code, p_is_active) returning id into v_id;
  else
    update core.entities set code = p_code, name = p_name, country_code = p_country_code, currency_code = p_currency_code,
      is_active = p_is_active, updated_at = now() where tenant_id = p_tenant and id = p_id;
    if not found then raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
  end if;
  perform private.log(p_tenant, p_actor, case when p_id is null then 'entity.created' else 'entity.updated' end, 'entity', v_id,
    jsonb_build_object('name', p_name, 'code', p_code, 'active', p_is_active));
  return v_id;
end $$;

-- Custom roles -------------------------------------------------------------------------------

-- Nobody can give more rights than they have. Operators act for CNG and are not limited.
create function private.check_can_grant(p_tenant uuid, p_actor uuid, p_permissions text[]) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.is_operator(p_actor) and exists (
    select unnest(p_permissions) except select permission from private.member_permissions(p_tenant, p_actor) where entity_id is null) then
    raise exception 'Vous ne pouvez pas accorder ou retirer des droits que vous n''avez pas.' using errcode = '42501';
  end if;
end $$;

create function private.role_permissions(p_role uuid) returns text[] language sql stable set search_path = '' as $$
  select coalesce(array_agg(p.code order by p.code), '{}') from iam.role_permissions rp join iam.permissions p on p.id = rp.permission_id
  where rp.role_id = p_role
$$;

create function iam.list_roles(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.read');
  return jsonb_build_object(
    'permissions', (select jsonb_agg(jsonb_build_object('code', code, 'module', module, 'description', description) order by module, code) from iam.permissions),
    'items', (select jsonb_agg(jsonb_build_object('id', r.id, 'code', r.code, 'name', r.name, 'custom', r.tenant_id is not null,
        'permissions', private.role_permissions(r.id)) order by r.tenant_id is not null, r.name)
      from iam.roles r where r.code <> 'platform_admin' and (r.tenant_id is null or r.tenant_id = p_tenant)));
end $$;

create function iam.save_role(p_tenant uuid, p_actor uuid, p_id uuid, p_name text, p_permissions text[]) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := coalesce(p_id, gen_random_uuid());
begin
  perform private.lock_tenant(p_tenant, p_actor, 'roles.manage');
  if exists (select unnest(p_permissions) except select code from iam.permissions) then raise exception 'Droit inconnu.'; end if;
  if exists (select 1 from iam.roles where (tenant_id is null or tenant_id = p_tenant) and lower(name) = lower(p_name) and id <> v_id) then
    raise exception 'Un rôle porte déjà ce nom.';
  end if;
  if p_id is null then
    perform private.check_can_grant(p_tenant, p_actor, p_permissions);
    insert into iam.roles (id, code, name, is_system, tenant_id) values (v_id, 'custom_' || v_id, p_name, false, p_tenant);
  else
    perform private.check_can_grant(p_tenant, p_actor, p_permissions || private.role_permissions(p_id));
    -- A person must not raise their own rights, and must not lose them by accident.
    if exists (select 1 from iam.member_roles mr join iam.tenant_memberships m on m.id = mr.membership_id
        where mr.role_id = p_id and m.user_id = p_actor and m.tenant_id = p_tenant) then
      raise exception 'Vous ne pouvez pas modifier un rôle que vous avez.';
    end if;
    update iam.roles set name = p_name where id = p_id and tenant_id = p_tenant;
    if not found then raise exception 'Rôle introuvable.' using errcode = 'P0002'; end if;
    delete from iam.role_permissions where role_id = p_id;
  end if;
  insert into iam.role_permissions (role_id, permission_id) select v_id, id from iam.permissions where code = any (p_permissions);
  perform private.log(p_tenant, p_actor, 'role.saved', 'role', v_id, jsonb_build_object('name', p_name, 'permissions', p_permissions));
  return v_id;
end $$;

create function iam.delete_role(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  perform private.lock_tenant(p_tenant, p_actor, 'roles.manage');
  if exists (select 1 from iam.member_roles where role_id = p_id and tenant_id = p_tenant) then
    raise exception 'Ce rôle est encore attribué à des membres.';
  end if;
  delete from iam.roles where id = p_id and tenant_id = p_tenant returning name into v_name;
  if v_name is null then raise exception 'Rôle introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'role.deleted', 'role', p_id, jsonb_build_object('name', v_name));
end $$;

-- Access -------------------------------------------------------------------------------------

-- The other tables of core (departments, cost centers) were writable from the browser.
revoke all on all tables in schema core from anon, authenticated;
revoke all on iam.member_roles from anon, authenticated;
grant usage on schema core to service_role;
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'private'::regnamespace and proname in ('create_default_entity',
    'member_permissions', 'has_permission', 'has_permission_somewhere', 'tenant_has_feature', 'is_operator', 'lock_tenant', 'log',
    'check_can_grant', 'role_permissions') loop
    execute format('revoke all on function %s from public', f);
  end loop;
  foreach f in array array['iam.access(uuid, uuid)', 'core.list_entities(uuid, uuid)',
    'core.save_entity(uuid, uuid, uuid, text, text, text, text, boolean)', 'iam.list_roles(uuid, uuid)',
    'iam.save_role(uuid, uuid, uuid, text, text[])', 'iam.delete_role(uuid, uuid, uuid)']::regprocedure[] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
-- Used by the read policies.
grant execute on function private.has_permission(uuid, uuid, text, uuid), private.has_permission_somewhere(uuid, uuid, text) to authenticated;
