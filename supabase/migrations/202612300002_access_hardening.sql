-- Table privileges, role-aware policies and an append-only audit log.
-- Rule for later modules: every business table gets a tenant_id, RLS enabled, explicit grants,
-- and policies based on public.has_tenant_role(tenant_id, ...).

grant usage on schema pilot, iam, licensing, configuration, audit to authenticated, service_role;
grant select, insert, update, delete on all tables in schema pilot, iam, licensing, configuration to service_role;
grant select, insert on audit.events to service_role;
grant select on pilot.tenants, pilot.platform_operators, iam.tenant_memberships, licensing.packages,
  licensing.tenant_subscriptions, configuration.tenant_settings, audit.events to authenticated;

-- True when the caller is an active member of this active tenant (with one of the roles, if given).
create or replace function public.has_tenant_role(p_tenant_id uuid, p_roles text[] default null)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from iam.tenant_memberships m join pilot.tenants t on t.id = m.tenant_id
    where m.tenant_id = p_tenant_id and m.user_id = (select auth.uid())
      and m.status = 'active' and t.status = 'active'
      and (p_roles is null or m.role = any (p_roles))
  )
$$;

drop policy if exists tenant_member_read_tenant on pilot.tenants;
create policy tenant_member_read_tenant on pilot.tenants for select to authenticated
  using (public.has_tenant_role(id));

drop policy if exists memberships_read_own_tenant on iam.tenant_memberships;
create policy memberships_read on iam.tenant_memberships for select to authenticated
  using (user_id = (select auth.uid()) or public.has_tenant_role(tenant_id, array['tenant_admin']));

drop policy if exists tenant_member_read_subscription on licensing.tenant_subscriptions;
create policy tenant_admin_read_subscription on licensing.tenant_subscriptions for select to authenticated
  using (public.has_tenant_role(tenant_id, array['tenant_admin']));

drop policy if exists tenant_settings_read_own_tenant on configuration.tenant_settings;
create policy tenant_settings_read on configuration.tenant_settings for select to authenticated
  using (public.has_tenant_role(tenant_id));

drop policy if exists audit_read_own_tenant on audit.events;
create policy audit_read_admin on audit.events for select to authenticated
  using (public.has_tenant_role(tenant_id, array['tenant_admin']) or public.is_active_pilot_operator());

-- Writes go through the backend; support and auditor operators are read-only.
drop policy if exists pilot_operator_manage_packages on licensing.packages;
create policy pilot_operator_read_packages on licensing.packages for select to authenticated
  using (public.is_active_pilot_operator());
drop policy if exists pilot_operator_manage_invitations on iam.tenant_invitations;

-- Superseded by has_tenant_role, which also supports users belonging to several companies.
drop function if exists public.current_tenant_id();

-- Only administrators may create tenants (the first version accepted any operator).
create or replace function public.pilot_create_tenant(
  p_actor_id uuid, p_legal_name text, p_slug text, p_package_code text, p_country_code char(2) default 'FR'
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_tenant_id uuid; v_package_id uuid;
begin
  if not exists (select 1 from pilot.platform_operators po
                 where po.user_id = p_actor_id and po.is_active and po.role = 'pilot_admin') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if length(trim(p_legal_name)) < 2 or p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' then
    raise exception 'invalid_tenant_input' using errcode = '22023';
  end if;
  select id into v_package_id from licensing.packages where code = p_package_code and is_active;
  if v_package_id is null then raise exception 'package_not_found' using errcode = '22023'; end if;
  insert into pilot.tenants (legal_name, slug, country_code, status)
  values (trim(p_legal_name), p_slug, upper(p_country_code), 'active') returning id into v_tenant_id;
  insert into licensing.tenant_subscriptions (tenant_id, package_id, status)
  values (v_tenant_id, v_package_id, 'active');
  insert into configuration.tenant_settings (tenant_id) values (v_tenant_id);
  insert into audit.events (tenant_id, actor_user_id, action, resource_type, resource_id)
  values (v_tenant_id, p_actor_id, 'tenant.created', 'tenant', v_tenant_id::text);
  return v_tenant_id;
end $$;
