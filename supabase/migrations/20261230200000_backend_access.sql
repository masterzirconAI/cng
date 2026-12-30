-- Prepares the existing CNG database for the application: the backend writes, the browser only reads.
-- Additive: no table or column is removed.

-- Members of a suspended or closed company lose access, in every module.
create or replace function private.is_tenant_member(p_tenant_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from iam.tenant_memberships m join platform.tenants t on t.id = m.tenant_id
    where m.tenant_id = p_tenant_id and m.user_id = (select auth.uid())
      and m.status = 'active' and t.status in ('trial', 'active'))
$$;

-- A company administrator could change the status of their own company, or rewrite the audit log.
revoke insert, update, delete on all tables in schema platform, audit from authenticated;
drop policy tenant_select on audit.events;
create policy tenant_admin_select on audit.events for select to authenticated
  using (private.has_tenant_role(tenant_id, array['tenant_admin', 'platform_admin']));

-- The API sends its request id with each database call: an audit event can be matched with the API logs.
create function private.request_id() returns text language sql stable set search_path = '' as
  $$ select left(nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-request-id', 64) $$;
alter table audit.events add column request_id text default private.request_id();

-- Invoicing lives in the billing schema. These four empty tables let users edit issued invoices.
revoke all on finance.customers, finance.invoices, finance.invoice_lines, finance.payments from authenticated;

grant usage on schema platform, iam, licensing, audit to service_role;
grant select on platform.tenants, platform.pilot_operators, licensing.packages to service_role;
grant select on iam.tenant_memberships to service_role;
grant select, insert on audit.events to service_role;

-- Called by the backend for a signed-in operator, whose registration is checked again here.
create function platform.create_tenant(
  p_actor_id uuid, p_legal_name text, p_slug text, p_package_code text, p_country_code text default 'FR'
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_tenant_id uuid; v_package_id uuid;
begin
  if not exists (select 1 from platform.pilot_operators where user_id = p_actor_id and is_active) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  if length(trim(p_legal_name)) < 2 or p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' then
    raise exception 'invalid_tenant_input' using errcode = '22023';
  end if;
  select id into v_package_id from licensing.packages where code = p_package_code and is_active;
  if v_package_id is null then raise exception 'package_not_found' using errcode = '22023'; end if;
  insert into platform.tenants (legal_name, display_name, slug, country_code, status)
  values (trim(p_legal_name), trim(p_legal_name), p_slug, upper(p_country_code), 'active') returning id into v_tenant_id;
  insert into licensing.subscriptions (tenant_id, package_id, status) values (v_tenant_id, v_package_id, 'active');
  insert into platform.tenant_settings (tenant_id) values (v_tenant_id);
  insert into audit.events (tenant_id, actor_user_id, action, resource_type, resource_id)
  values (v_tenant_id, p_actor_id, 'tenant.created', 'tenant', v_tenant_id::text);
  return v_tenant_id;
end $$;
revoke all on function platform.create_tenant(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function platform.create_tenant(uuid, text, text, text, text) to service_role;

-- An invited member becomes active once their email address is confirmed.
create function private.activate_invited_memberships() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.email_confirmed_at is not null and old.email_confirmed_at is null then
    update iam.tenant_memberships set status = 'active' where user_id = new.id and status = 'invited';
  end if;
  return new;
end $$;
revoke all on function private.request_id() from public;
grant execute on function private.request_id() to service_role;
revoke all on function private.activate_invited_memberships() from public;
create trigger cng_activate_invited_memberships after update of email_confirmed_at on auth.users
  for each row execute function private.activate_invited_memberships();
