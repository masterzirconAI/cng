-- Company members, enforcement of the licensed package, and company administration by the operators.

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

-- p_roles: [{"role": code, "entity_id": id or null for every entity}, ...]
create function private.check_roles(p_tenant uuid, p_actor uuid, p_roles jsonb) returns void
language plpgsql stable set search_path = '' as $$
declare x record; v_role uuid;
begin
  if jsonb_array_length(p_roles) = 0 then raise exception 'Choisissez au moins un rôle.'; end if;
  for x in select r ->> 'role' as code, (r ->> 'entity_id')::uuid as entity_id from jsonb_array_elements(p_roles) r loop
    -- platform_admin belongs to the platform: a company cannot assign it.
    select id into v_role from iam.roles where code = x.code and code <> 'platform_admin' and (tenant_id is null or tenant_id = p_tenant);
    if v_role is null then raise exception 'Ce rôle ne peut pas être attribué.'; end if;
    if x.entity_id is not null and not exists (select 1 from core.entities where tenant_id = p_tenant and id = x.entity_id) then
      raise exception 'Société introuvable.' using errcode = 'P0002';
    end if;
    perform private.check_can_grant(p_tenant, p_actor, private.role_permissions(v_role));
  end loop;
end $$;

create function private.set_member_roles(p_tenant uuid, p_actor uuid, p_membership uuid, p_roles jsonb) returns void
language plpgsql set search_path = '' as $$
declare x record;
begin
  perform private.check_roles(p_tenant, p_actor, p_roles);
  -- Changing someone's roles requires having all the rights they lose or gain.
  for x in select role_id from iam.member_roles where membership_id = p_membership loop
    perform private.check_can_grant(p_tenant, p_actor, private.role_permissions(x.role_id));
  end loop;
  delete from iam.member_roles where membership_id = p_membership;
  insert into iam.member_roles (tenant_id, membership_id, role_id, entity_id)
  select distinct p_tenant, p_membership, r.id, (item ->> 'entity_id')::uuid
  from jsonb_array_elements(p_roles) item join iam.roles r on r.code = item ->> 'role';
end $$;

create function private.member_roles(p_membership uuid) returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('role', r.code, 'entity_id', mr.entity_id) order by r.name, mr.entity_id), '[]')
  from iam.member_roles mr join iam.roles r on r.id = mr.role_id where mr.membership_id = p_membership
$$;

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
create function iam.check_new_member(p_tenant uuid, p_actor uuid, p_roles jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  if not exists (select 1 from platform.tenants where id = p_tenant and status in ('trial', 'active')) then
    raise exception 'Cette entreprise n''est pas active.';
  end if;
  perform private.check_roles(p_tenant, p_actor, p_roles);
end $$;

create function iam.user_id_by_email(p_email text) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from auth.users where lower(email) = lower(p_email) and deleted_at is null limit 1
$$;

create function iam.add_member(p_tenant uuid, p_actor uuid, p_user uuid, p_roles jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare m iam.tenant_memberships; v_status iam.membership_status; v_id uuid;
begin
  perform iam.check_new_member(p_tenant, p_actor, p_roles);
  select * into m from iam.tenant_memberships where tenant_id = p_tenant and user_id = p_user;
  if m.status in ('active', 'suspended') then raise exception 'Cette personne est déjà membre de l''entreprise.'; end if;
  if m.id is null or m.status = 'revoked' then perform private.check_free_seat(p_tenant); end if;
  select case when email_confirmed_at is null then 'invited' else 'active' end into v_status from auth.users where id = p_user;
  insert into iam.tenant_memberships (tenant_id, user_id, status) values (p_tenant, p_user, v_status)
  on conflict (tenant_id, user_id) do update set status = excluded.status returning id into v_id;
  perform private.set_member_roles(p_tenant, p_actor, v_id, p_roles);
  perform private.log(p_tenant, p_actor, 'member.invited', 'member', v_id, jsonb_build_object(
    'email', (select email from auth.users where id = p_user), 'roles', private.member_roles(v_id)));
  return v_status;
end $$;

create function iam.update_member(p_tenant uuid, p_actor uuid, p_id uuid, p_roles jsonb, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
declare m iam.tenant_memberships; u auth.users; v_status iam.membership_status; v_old jsonb; v_new jsonb;
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  select * into m from iam.tenant_memberships where tenant_id = p_tenant and id = p_id;
  if m.id is null then raise exception 'Membre introuvable.' using errcode = 'P0002'; end if;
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

create function iam.list_members(p_tenant uuid, p_actor uuid) returns jsonb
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
      from iam.tenant_memberships m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant));
end $$;

create function audit.list_events(p_tenant uuid, p_actor uuid, p_offset int, p_limit int) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'audit.read');
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.id desc), '[]') from (
    select e.id, e.action, e.resource_type, e.resource_id, e.metadata, e.occurred_at, e.request_id, u.email as actor_email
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

-- Access -------------------------------------------------------------------------------------

grant select on licensing.subscriptions to service_role;

do $$ declare f text; begin
  foreach f in array array['licensing.tenant_license(uuid)', 'iam.check_new_member(uuid, uuid, jsonb)', 'iam.user_id_by_email(text)',
    'iam.add_member(uuid, uuid, uuid, jsonb)', 'iam.update_member(uuid, uuid, uuid, jsonb, text)', 'iam.list_members(uuid, uuid)',
    'audit.list_events(uuid, uuid, int, int)', 'platform.update_tenant(uuid, uuid, text, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  foreach f in array array['private.check_roles(uuid, uuid, jsonb)', 'private.set_member_roles(uuid, uuid, uuid, jsonb)', 'private.member_roles(uuid)', 'private.check_free_seat(uuid)'] loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
