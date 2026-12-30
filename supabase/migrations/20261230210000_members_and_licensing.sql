-- Company members, enforcement of the licensed package, and company administration by the operators.

-- A package gives access while its subscription is running. all_modules covers every feature.
create function private.tenant_has_feature(p_tenant_id uuid, p_feature text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from licensing.subscriptions s join licensing.packages p on p.id = s.package_id
    where s.tenant_id = p_tenant_id and s.status in ('trialing', 'active') and s.starts_at <= now()
      and (s.ends_at is null or s.ends_at > now())
      and (p.feature_flags -> 'all_modules' = 'true' or p.feature_flags -> p_feature = 'true'))
$$;
revoke all on function private.tenant_has_feature(uuid, text) from public;

create function licensing.tenant_license(p_tenant uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('package_code', p.code, 'package_name', p.name, 'status', s.status, 'ends_at', s.ends_at,
    'max_users', p.max_users,
    'used_users', (select count(*) from iam.tenant_memberships m where m.tenant_id = p_tenant and m.status in ('invited', 'active')),
    'features', (select coalesce(jsonb_agg(f), '[]') from unnest(array['finance', 'hr', 'time_tracking', 'payroll', 'procurement',
      'inventory', 'crm', 'projects', 'documents', 'workflows', 'ai']) f where private.tenant_has_feature(p_tenant, f)))
  from licensing.subscriptions s join licensing.packages p on p.id = s.package_id where s.tenant_id = p_tenant
$$;

-- Members ------------------------------------------------------------------------------------

-- Locks the company, then checks that the caller manages it: concurrent changes run one after the other.
create function private.lock_managed_tenant(p_tenant uuid, p_actor uuid) returns void
language plpgsql set search_path = '' as $$
begin
  perform 1 from platform.tenants where id = p_tenant for update;
  if not found then raise exception 'Entreprise introuvable.' using errcode = 'P0002'; end if;
  if not exists (select 1 from platform.pilot_operators where user_id = p_actor and is_active)
    and not exists (select 1 from iam.tenant_memberships m join platform.tenants t on t.id = m.tenant_id
      where m.tenant_id = p_tenant and m.user_id = p_actor and m.status = 'active'
        and m.role_code = 'tenant_admin' and t.status in ('trial', 'active')) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

create function private.check_role(p_role text) returns void language plpgsql stable set search_path = '' as $$
begin
  -- platform_admin gives rights in the company but belongs to the platform: a company cannot assign it.
  if p_role = 'platform_admin' or not exists (select 1 from iam.roles where code = p_role) then
    raise exception 'Ce rôle ne peut pas être attribué.';
  end if;
end $$;

create function private.check_free_seat(p_tenant uuid) returns void language plpgsql stable set search_path = '' as $$
declare v jsonb := licensing.tenant_license(p_tenant);
begin
  if v is null or v ->> 'status' not in ('trialing', 'active') then
    raise exception 'L''abonnement de cette entreprise n''est pas actif.';
  end if;
  if (v ->> 'used_users')::int >= (v ->> 'max_users')::int then
    raise exception 'La limite de % utilisateurs de l''offre % est atteinte.', v ->> 'max_users', v ->> 'package_name';
  end if;
end $$;

-- Run before an invitation email is sent.
create function iam.check_new_member(p_tenant uuid, p_actor uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_managed_tenant(p_tenant, p_actor);
  if not exists (select 1 from platform.tenants where id = p_tenant and status in ('trial', 'active')) then
    raise exception 'Cette entreprise n''est pas active.';
  end if;
  perform private.check_role(p_role);
end $$;

create function iam.user_id_by_email(p_email text) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from auth.users where lower(email) = lower(p_email) and deleted_at is null limit 1
$$;

create function iam.add_member(p_tenant uuid, p_actor uuid, p_user uuid, p_role text) returns text
language plpgsql security definer set search_path = '' as $$
declare m iam.tenant_memberships; v_status iam.membership_status; v_id uuid;
begin
  perform iam.check_new_member(p_tenant, p_actor, p_role);
  select * into m from iam.tenant_memberships where tenant_id = p_tenant and user_id = p_user;
  if m.status in ('active', 'suspended') then raise exception 'Cette personne est déjà membre de l''entreprise.'; end if;
  if m.id is null or m.status = 'revoked' then perform private.check_free_seat(p_tenant); end if;
  select case when email_confirmed_at is null then 'invited' else 'active' end into v_status from auth.users where id = p_user;
  insert into iam.tenant_memberships (tenant_id, user_id, role_id, role_code, status)
  values (p_tenant, p_user, (select id from iam.roles where code = p_role), p_role, v_status)
  on conflict (tenant_id, user_id) do update set role_id = excluded.role_id, role_code = excluded.role_code, status = excluded.status
  returning id into v_id;
  insert into audit.events (tenant_id, actor_user_id, action, resource_type, resource_id, metadata)
  values (p_tenant, p_actor, 'member.invited', 'member', v_id::text,
    jsonb_build_object('email', (select email from auth.users where id = p_user), 'role', p_role));
  return v_status;
end $$;

create function iam.update_member(p_tenant uuid, p_actor uuid, p_id uuid, p_role text, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare m iam.tenant_memberships; u auth.users; v_status iam.membership_status;
begin
  perform private.lock_managed_tenant(p_tenant, p_actor);
  select * into m from iam.tenant_memberships where tenant_id = p_tenant and id = p_id;
  if m.id is null then raise exception 'Membre introuvable.' using errcode = 'P0002'; end if;
  -- Also guarantees that a company never loses its last administrator.
  if m.user_id = p_actor then raise exception 'Vous ne pouvez pas modifier votre propre accès.'; end if;
  if p_role <> m.role_code then perform private.check_role(p_role); end if;
  if p_status not in ('active', 'suspended', 'revoked') then raise exception 'Statut inconnu.'; end if;
  select * into u from auth.users where id = m.user_id;
  v_status := case when p_status = 'active' and u.email_confirmed_at is null then 'invited' else p_status end;
  if v_status in ('invited', 'active') and m.status not in ('invited', 'active') then
    perform private.check_free_seat(p_tenant);
  end if;
  if v_status = m.status and p_role = m.role_code then return; end if;
  update iam.tenant_memberships set role_code = p_role, status = v_status,
    role_id = (select id from iam.roles where code = p_role) where id = p_id;
  insert into audit.events (tenant_id, actor_user_id, action, resource_type, resource_id, metadata)
  values (p_tenant, p_actor, 'member.updated', 'member', p_id::text, jsonb_build_object('email', u.email,
    'role', p_role, 'status', v_status, 'previous_role', m.role_code, 'previous_status', m.status));
end $$;

create function iam.list_members(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_managed_tenant(p_tenant, p_actor);
  return jsonb_build_object(
    'license', licensing.tenant_license(p_tenant),
    'roles', (select jsonb_agg(jsonb_build_object('code', code, 'name', name) order by code) from iam.roles where code <> 'platform_admin'),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'user_id', m.user_id, 'email', u.email,
        'role', m.role_code, 'status', m.status, 'created_at', m.created_at) order by u.email), '[]')
      from iam.tenant_memberships m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant));
end $$;

create function audit.list_events(p_tenant uuid, p_actor uuid, p_offset int, p_limit int) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_managed_tenant(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.id desc), '[]') from (
    select e.id, e.action, e.resource_type, e.resource_id, e.metadata, e.occurred_at, u.email as actor_email
    from audit.events e left join auth.users u on u.id = e.actor_user_id
    where e.tenant_id = p_tenant order by e.id desc offset p_offset limit p_limit) x);
end $$;
create index idx_audit_events_tenant_id on audit.events (tenant_id, id desc);

-- Companies ----------------------------------------------------------------------------------

create function platform.update_tenant(p_actor uuid, p_tenant uuid, p_status text, p_package_code text) returns void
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
    if (select count(*) from iam.tenant_memberships where tenant_id = p_tenant and status in ('invited', 'active')) > p.max_users then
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

-- Billing is part of the finance feature. Reading stays possible without it: invoices must remain available.
create or replace function billing.check_writer(p_tenant uuid, p_actor uuid) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from iam.tenant_memberships m join platform.tenants t on t.id = m.tenant_id
      where m.tenant_id = p_tenant and m.user_id = p_actor and m.status = 'active' and t.status in ('trial', 'active')
        and m.role_code in ('tenant_admin', 'platform_admin', 'accountant'))
    or not private.tenant_has_feature(p_tenant, 'finance') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

-- Access -------------------------------------------------------------------------------------

-- Memberships now only change through the functions above.
revoke insert, update on iam.tenant_memberships from service_role;
grant select on licensing.subscriptions to service_role;

do $$ declare f text; begin
  foreach f in array array['licensing.tenant_license(uuid)', 'iam.check_new_member(uuid, uuid, text)', 'iam.user_id_by_email(text)',
    'iam.add_member(uuid, uuid, uuid, text)', 'iam.update_member(uuid, uuid, uuid, text, text)', 'iam.list_members(uuid, uuid)',
    'audit.list_events(uuid, uuid, int, int)', 'platform.update_tenant(uuid, uuid, text, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['private.lock_managed_tenant(uuid, uuid)', 'private.check_role(text)', 'private.check_free_seat(uuid)'] loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
