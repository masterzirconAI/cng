-- API keys for machines, and measure of the use of the API.
--
-- A key is a technical account of Supabase Auth, member of a single company with its own roles. The
-- application exchanges the key for a one hour access token, so every existing check applies to it.
-- The secret is the password of that account: Supabase only keeps its hash, and CNG never stores it.

create table iam.api_keys (
  user_id uuid primary key references auth.users(id) on delete cascade,
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 60),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  revoked_at timestamptz,
  last_used_at timestamptz
);
create index idx_api_keys_tenant on iam.api_keys (tenant_id);
create index idx_api_keys_created_by on iam.api_keys (created_by);
alter table iam.api_keys enable row level security;
revoke all on iam.api_keys from anon, authenticated;

create function private.is_api_key(p_user uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from iam.api_keys where user_id = p_user)
$$;

create function private.key_is_over(p_user uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from iam.api_keys where user_id = p_user and (revoked_at is not null or expires_at <= now()))
$$;

-- Existing functions, adapted to keys --------------------------------------------------------

-- A key that is over has no right left, even with a token still valid. A key never manages access,
-- whatever its roles: it could otherwise create accounts that outlive it.
create or replace function private.member_permissions(p_tenant uuid, p_user uuid)
returns table (permission text, entity_id uuid) language sql stable security definer set search_path = '' as $$
  select distinct p.code, mr.entity_id
  from iam.tenant_memberships m
  join platform.tenants t on t.id = m.tenant_id and t.status in ('trial', 'active')
  join iam.member_roles mr on mr.membership_id = m.id
  join iam.role_permissions rp on rp.role_id = mr.role_id
  join iam.permissions p on p.id = rp.permission_id
  where m.tenant_id = p_tenant and m.user_id = p_user and m.status = 'active'
    and not private.key_is_over(p_user)
    and (p.code not in ('users.manage', 'roles.manage') or not private.is_api_key(p_user))
$$;

create or replace function iam.access(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_all text[];
begin
  if not exists (select 1 from iam.tenant_memberships m join platform.tenants t on t.id = m.tenant_id
      where m.tenant_id = p_tenant and m.user_id = p_actor and m.status = 'active' and t.status in ('trial', 'active')) or private.key_is_over(p_actor) then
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

-- What people read in the audit log and in "created by".
create or replace function private.email_of(p_user uuid) returns text language sql stable security definer set search_path = '' as $$
  select coalesce((select 'Clé d''API ' || name from iam.api_keys where user_id = p_user), (select email from auth.users where id = p_user))
$$;

create or replace function audit.list_events(p_tenant uuid, p_actor uuid, p_offset int, p_limit int) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'audit.read');
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.id desc), '[]') from (
    select e.id, e.action, e.resource_type, e.resource_id, e.metadata, e.occurred_at, e.request_id, private.email_of(e.actor_user_id) as actor_email
    from audit.events e
    where e.tenant_id = p_tenant order by e.id desc offset p_offset limit p_limit) x);
end $$;

-- Keys are not people: they take no seat and are not offered as colleagues.
create or replace function licensing.tenant_license(p_tenant uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('package_code', p.code, 'package_name', p.name, 'status', s.status, 'ends_at', s.ends_at,
    'max_users', p.max_users,
    'used_users', (select count(*) from iam.tenant_memberships m where m.tenant_id = p_tenant and m.status in ('invited', 'active') and not private.is_api_key(m.user_id)),
    'features', (select coalesce(jsonb_agg(f), '[]') from unnest(array['finance', 'hr', 'time_tracking', 'payroll', 'procurement',
      'inventory', 'crm', 'projects', 'documents', 'workflows', 'ai']) f where private.tenant_has_feature(p_tenant, f)))
  from licensing.subscriptions s join licensing.packages p on p.id = s.package_id where s.tenant_id = p_tenant
$$;

create or replace function platform.update_tenant(p_actor uuid, p_tenant uuid, p_status text, p_package_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare t platform.tenants; v_old jsonb; p licensing.packages;
begin
  if not exists (select 1 from platform.pilot_operators where user_id = p_actor and is_active) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  select * into t from platform.tenants where id = p_tenant for update;
  if t.id is null then raise exception 'Entreprise introuvable.' using errcode = 'P0002'; end if;
  v_old := licensing.tenant_license(p_tenant);
  select * into p from licensing.packages where code = p_package_code and (is_active or code = v_old ->> 'package_code');
  if p.id is null then raise exception 'Offre introuvable.' using errcode = 'P0002'; end if;
  if p.code is distinct from v_old ->> 'package_code' then
    if (select count(*) from iam.tenant_memberships where tenant_id = p_tenant and status in ('invited', 'active') and not private.is_api_key(user_id)) > p.max_users then
      raise exception 'Cette entreprise a plus d''utilisateurs que n''en permet l''offre %.', p.name;
    end if;
    insert into licensing.subscriptions (tenant_id, package_id, status) values (p_tenant, p.id, 'active')
    on conflict (tenant_id) do update set package_id = excluded.package_id;
  end if;
  update platform.tenants set status = p_status::platform.tenant_status, updated_at = now() where id = p_tenant;
  if p_status <> t.status::text or p.code is distinct from v_old ->> 'package_code' then
    insert into audit.events (tenant_id, actor_user_id, action, resource_type, resource_id, metadata)
    values (p_tenant, p_actor, 'tenant.updated', 'tenant', p_tenant::text, jsonb_build_object('status', p_status,
      'package', p.code, 'previous_status', t.status, 'previous_package', v_old ->> 'package_code'));
  end if;
end $$;

create or replace function iam.list_members(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.read');
  return jsonb_build_object(
    'license', licensing.tenant_license(p_tenant),
    'roles', (select jsonb_agg(jsonb_build_object('code', code, 'name', name) order by tenant_id is not null, name) from iam.roles
      where code <> 'platform_admin' and (tenant_id is null or tenant_id = p_tenant)),
    'entities', (select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) order by code) from core.entities where tenant_id = p_tenant),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'user_id', m.user_id, 'email', u.email,
        'roles', private.member_roles(m.id), 'status', m.status, 'created_at', m.created_at) order by u.email), '[]')
      from iam.tenant_memberships m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant and not private.is_api_key(m.user_id)));
end $$;

create or replace function iam.update_member(p_tenant uuid, p_actor uuid, p_id uuid, p_roles jsonb, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare m iam.tenant_memberships; u auth.users; v_status iam.membership_status; v_old jsonb; v_new jsonb;
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  select * into m from iam.tenant_memberships where tenant_id = p_tenant and id = p_id;
  if m.id is null or private.is_api_key(m.user_id) then raise exception 'Membre introuvable.' using errcode = 'P0002'; end if;
  -- Also guarantees that a company never loses its last administrator.
  if m.user_id = p_actor then raise exception 'Vous ne pouvez pas modifier votre propre accès.'; end if;
  if p_status not in ('active', 'suspended', 'revoked') then raise exception 'Statut inconnu.'; end if;
  select * into u from auth.users where id = m.user_id;
  v_status := case when p_status = 'active' and u.email_confirmed_at is null then 'invited' else p_status end;
  if v_status in ('invited', 'active') and m.status not in ('invited', 'active') then
    perform private.check_free_seat(p_tenant);
  end if;
  v_old := private.member_roles(p_id);
  perform private.set_member_roles(p_tenant, p_actor, p_id, p_roles);
  v_new := private.member_roles(p_id);
  if v_status = m.status and v_new = v_old then return; end if;
  update iam.tenant_memberships set status = v_status where id = p_id;
  perform private.log(p_tenant, p_actor, 'member.updated', 'member', p_id, jsonb_build_object('email', u.email,
    'roles', v_new, 'status', v_status, 'previous_roles', v_old, 'previous_status', m.status));
end $$;

create or replace function hr.list_employees(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('me', private.employee_of(p_tenant, p_actor),
    'departments', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) order by name), '[]')
      from core.departments where tenant_id = p_tenant),
    -- Accounts of the company, to link to an employee file.
    'accounts', case when private.has_permission_somewhere(p_tenant, p_actor, 'hr.employee.manage') then (
      select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', u.email) order by u.email), '[]')
      from iam.tenant_memberships m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant and m.status in ('active', 'invited') and not private.is_api_key(m.user_id)) else '[]' end,
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'entity_id', e.entity_id, 'first_name', e.first_name, 'last_name', e.last_name,
        'email', coalesce(e.email, ''), 'job_title', coalesce(e.job_title, ''), 'department_id', e.department_id, 'department', d.name,
        'manager_id', e.manager_id, 'manager', private.employee_name(m), 'can_manage', x.can_manage)
        || case when x.is_full then jsonb_build_object('employee_number', e.employee_number, 'user_id', e.user_id, 'status', e.status,
          'hire_date', e.hire_date, 'termination_date', e.termination_date, 'weekly_hours', e.weekly_hours) else '{}' end
        order by e.last_name, e.first_name), '[]')
      from hr.employees e left join hr.employees m on m.id = e.manager_id left join core.departments d on d.id = e.department_id
      cross join lateral (select private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id) as can_manage,
        e.user_id is not distinct from p_actor or private.has_permission(p_tenant, p_actor, 'hr.contract.read', e.entity_id)
          or private.has_permission(p_tenant, p_actor, 'hr.employee.manage', e.entity_id) or private.manages(p_tenant, p_actor, e.id) as is_full) x
      where e.tenant_id = p_tenant and (x.is_full
        or (e.status in ('active', 'on_leave') and private.has_permission(p_tenant, p_actor, 'hr.employee.read', e.entity_id)))));
end $$;

create or replace function crm.choices(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_crm_read(p_tenant, p_actor);
  return jsonb_build_object('customers', private.customer_choices(p_tenant),
    'owners', (select coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'email', private.email_of(m.user_id)) order by private.email_of(m.user_id)), '[]')
      from iam.tenant_memberships m where m.tenant_id = p_tenant and m.status = 'active' and not private.is_api_key(m.user_id) and private.has_permission_somewhere(p_tenant, m.user_id, 'crm.read')));
end $$;

create or replace function projects.choices(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'projects.manage') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object('customers', private.customer_choices(p_tenant),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('id', user_id, 'email', private.email_of(user_id)) order by private.email_of(user_id)), '[]')
      from iam.tenant_memberships where tenant_id = p_tenant and status = 'active' and not private.is_api_key(user_id)));
end $$;

-- Keys ---------------------------------------------------------------------------------------

-- Run before the technical account is created.
create function iam.check_new_api_key(p_tenant uuid, p_actor uuid, p_name text, p_roles jsonb, p_expires_at timestamptz) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  if not exists (select 1 from platform.tenants where id = p_tenant and status in ('trial', 'active')) then
    raise exception 'Cette entreprise n''est pas active.';
  end if;
  perform private.check_roles(p_tenant, p_actor, p_roles);
  if p_expires_at <= now() or p_expires_at > now() + interval '366 days' then raise exception 'Une clé dure un an au maximum.'; end if;
  if exists (select 1 from iam.api_keys where tenant_id = p_tenant and lower(name) = lower(p_name) and not private.key_is_over(user_id)) then
    raise exception 'Une clé active porte déjà ce nom.';
  end if;
  if (select count(*) from iam.api_keys where tenant_id = p_tenant and not private.key_is_over(user_id)) >= 50 then
    raise exception 'Une entreprise peut avoir 50 clés actives.';
  end if;
end $$;

create function iam.add_api_key(p_tenant uuid, p_actor uuid, p_user uuid, p_name text, p_roles jsonb, p_expires_at timestamptz) returns void
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform iam.check_new_api_key(p_tenant, p_actor, p_name, p_roles, p_expires_at);
  -- Only a fresh account can become a key, never the account of a person.
  if exists (select 1 from iam.tenant_memberships where user_id = p_user) then raise exception 'not_authorized' using errcode = '42501'; end if;
  insert into iam.api_keys (user_id, tenant_id, name, created_by, expires_at) values (p_user, p_tenant, p_name, p_actor, p_expires_at);
  insert into iam.tenant_memberships (tenant_id, user_id, status) values (p_tenant, p_user, 'active') returning id into v_id;
  perform private.set_member_roles(p_tenant, p_actor, v_id, p_roles);
  perform private.log(p_tenant, p_actor, 'api_key.created', 'api_key', p_user,
    jsonb_build_object('name', p_name, 'roles', private.member_roles(v_id), 'expires_at', p_expires_at));
end $$;

create function iam.revoke_api_key(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  update iam.api_keys set revoked_at = now() where tenant_id = p_tenant and user_id = p_id and revoked_at is null returning name into v_name;
  if not found then raise exception 'Clé introuvable.' using errcode = 'P0002'; end if;
  update iam.tenant_memberships set status = 'revoked' where tenant_id = p_tenant and user_id = p_id;
  perform private.log(p_tenant, p_actor, 'api_key.revoked', 'api_key', p_id, jsonb_build_object('name', v_name));
end $$;

-- Called when a key asks for a token: false if it cannot be used any more.
create function iam.use_api_key(p_user uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  update iam.api_keys k set last_used_at = now() from platform.tenants t
  where k.user_id = p_user and t.id = k.tenant_id and t.status in ('trial', 'active') and k.revoked_at is null and k.expires_at > now();
  return found;
end $$;

-- Use of the API -----------------------------------------------------------------------------

-- One line per hour, caller, endpoint and status. The route is a template: no identifier, no content.
create table platform.api_usage (
  hour timestamptz not null,
  tenant_id uuid references platform.tenants(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  method text not null,
  route text not null,
  status smallint not null,
  requests integer not null,
  duration_ms bigint not null,
  unique nulls not distinct (hour, tenant_id, user_id, method, route, status)
);
create index idx_api_usage_tenant on platform.api_usage (tenant_id, hour);
create index idx_api_usage_user on platform.api_usage (user_id, hour);
alter table platform.api_usage enable row level security;
revoke all on platform.api_usage from anon, authenticated;

create function platform.record_usage(p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into platform.api_usage as a (hour, tenant_id, user_id, method, route, status, requests, duration_ms)
  select date_trunc('hour', r.at), m.tenant_id, u.id, r.method, r.route, r.status, sum(r.requests), round(sum(r.duration_ms))
  from jsonb_to_recordset(p_rows) as r(at timestamptz, tenant_id uuid, user_id uuid, method text, route text, status smallint, requests int, duration_ms numeric)
  left join auth.users u on u.id = r.user_id
  -- A company only counts the calls of its members: a stranger trying its address does not add to its figures.
  left join iam.tenant_memberships m on m.tenant_id = r.tenant_id and m.user_id = r.user_id
  group by 1, 2, 3, 4, 5, 6
  on conflict (hour, tenant_id, user_id, method, route, status)
  do update set requests = a.requests + excluded.requests, duration_ms = a.duration_ms + excluded.duration_ms;
  delete from platform.api_usage where hour < now() - interval '90 days';
end $$;

-- p_tenant null: the whole platform.
create function private.usage_json(p_tenant uuid, p_days int) returns jsonb
language sql stable set search_path = '' as $$
  with u as (
    select a.* from platform.api_usage a where (p_tenant is null or a.tenant_id = p_tenant)
      and a.hour >= (date_trunc('day', now() at time zone 'Europe/Paris') - make_interval(days => p_days - 1)) at time zone 'Europe/Paris'
  ), total as (
    select coalesce(sum(requests), 0) as requests, coalesce(sum(requests) filter (where status >= 400), 0) as errors,
      round(sum(duration_ms) / nullif(sum(requests), 0)) as average_ms from u
  )
  select to_jsonb(total) || jsonb_build_object(
    'days', (select jsonb_agg(jsonb_build_object('day', d::date, 'requests', coalesce(x.requests, 0), 'errors', coalesce(x.errors, 0)) order by d)
      from generate_series((now() at time zone 'Europe/Paris')::date - (p_days - 1), (now() at time zone 'Europe/Paris')::date, interval '1 day') d
      left join (select (hour at time zone 'Europe/Paris')::date as day, sum(requests) as requests, sum(requests) filter (where status >= 400) as errors
        from u group by 1) x on x.day = d::date),
    'endpoints', (select coalesce(jsonb_agg(to_jsonb(x) order by x.requests desc, x.route), '[]') from (
      select method, route, sum(requests) as requests, coalesce(sum(requests) filter (where status >= 400), 0) as errors,
        round(sum(duration_ms) / sum(requests)) as average_ms from u group by method, route order by 3 desc, 2 limit 20) x))
  from total
$$;

create function iam.list_api_keys(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  return jsonb_build_object(
    'roles', (select jsonb_agg(jsonb_build_object('code', code, 'name', name) order by tenant_id is not null, name) from iam.roles
      where code <> 'platform_admin' and (tenant_id is null or tenant_id = p_tenant)),
    'entities', (select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) order by code) from core.entities where tenant_id = p_tenant),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', k.user_id, 'name', k.name, 'roles', private.member_roles(m.id),
        'status', case when k.revoked_at is not null then 'revoked' when k.expires_at <= now() then 'expired' else 'active' end,
        'created_by', private.email_of(k.created_by), 'created_at', k.created_at, 'expires_at', k.expires_at, 'last_used_at', k.last_used_at,
        'requests', coalesce(x.requests, 0), 'errors', coalesce(x.errors, 0)) order by private.key_is_over(k.user_id), k.name, k.created_at desc), '[]')
      from iam.api_keys k join iam.tenant_memberships m on m.tenant_id = k.tenant_id and m.user_id = k.user_id
      left join lateral (select sum(requests) as requests, sum(requests) filter (where status >= 400) as errors
        from platform.api_usage a where a.user_id = k.user_id and a.hour >= now() - interval '30 days') x on true
      where k.tenant_id = p_tenant));
end $$;

create function platform.tenant_usage(p_tenant uuid, p_actor uuid, p_days int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'audit.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return private.usage_json(p_tenant, p_days) || jsonb_build_object(
    'callers', (select coalesce(jsonb_agg(to_jsonb(x) order by x.requests desc), '[]') from (
      select private.email_of(user_id) as name, private.is_api_key(user_id) as api_key, sum(requests) as requests,
        coalesce(sum(requests) filter (where status >= 400), 0) as errors
      from platform.api_usage where tenant_id = p_tenant and hour >= now() - make_interval(days => p_days) group by user_id order by 3 desc limit 20) x));
end $$;

create function platform.usage_overview(p_actor uuid, p_days int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  return private.usage_json(null, p_days) || jsonb_build_object(
    'tenants', (select coalesce(jsonb_agg(to_jsonb(x) order by x.requests desc), '[]') from (
      select t.legal_name as name, sum(a.requests) as requests, coalesce(sum(a.requests) filter (where a.status >= 400), 0) as errors,
        count(distinct a.user_id) as callers
      from platform.api_usage a join platform.tenants t on t.id = a.tenant_id
      where a.hour >= now() - make_interval(days => p_days) group by t.id order by 2 desc limit 50) x));
end $$;

-- Access -------------------------------------------------------------------------------------

do $$ declare f text; begin
  foreach f in array array['iam.check_new_api_key(uuid, uuid, text, jsonb, timestamptz)', 'iam.add_api_key(uuid, uuid, uuid, text, jsonb, timestamptz)',
    'iam.revoke_api_key(uuid, uuid, uuid)', 'iam.use_api_key(uuid)', 'iam.list_api_keys(uuid, uuid)', 'platform.record_usage(jsonb)',
    'platform.tenant_usage(uuid, uuid, int)', 'platform.usage_overview(uuid, int)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['private.is_api_key(uuid)', 'private.key_is_over(uuid)', 'private.usage_json(uuid, int)'] loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
