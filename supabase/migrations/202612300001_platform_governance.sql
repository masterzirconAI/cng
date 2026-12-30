-- Sprint 1: platform operator registry, tenant invitations and governed provisioning.
-- Review and apply in a non-production Supabase project first.
create table if not exists pilot.platform_operators (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('pilot_admin','pilot_support','pilot_auditor')),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists iam.tenant_invitations (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null references pilot.tenants(id) on delete cascade,
  email text not null, role text not null check (role in ('tenant_admin','manager','employee','finance','hr')),
  token_hash text not null unique, invited_by uuid not null references auth.users(id),
  expires_at timestamptz not null, accepted_at timestamptz, created_at timestamptz not null default now()
);
create index if not exists ix_tenant_invites_tenant on iam.tenant_invitations(tenant_id);
create index if not exists ix_tenant_invites_email on iam.tenant_invitations(lower(email));

alter table pilot.tenants enable row level security;
alter table licensing.packages enable row level security;
alter table licensing.tenant_subscriptions enable row level security;
alter table pilot.platform_operators enable row level security;
alter table iam.tenant_invitations enable row level security;

create or replace function public.is_active_pilot_operator(required_role text default null)
returns boolean language sql stable security definer set search_path = '' as $$
 select exists(select 1 from pilot.platform_operators po where po.user_id=(select auth.uid()) and po.is_active
 and (required_role is null or po.role=required_role or po.role='pilot_admin'))
$$;

drop policy if exists pilot_operator_read_tenants on pilot.tenants;
create policy pilot_operator_read_tenants on pilot.tenants for select to authenticated using (public.is_active_pilot_operator());
drop policy if exists tenant_member_read_tenant on pilot.tenants;
create policy tenant_member_read_tenant on pilot.tenants for select to authenticated using (id=public.current_tenant_id());
create policy pilot_operator_manage_packages on licensing.packages for all to authenticated using(public.is_active_pilot_operator()) with check(public.is_active_pilot_operator());
create policy pilot_operator_read_subscriptions on licensing.tenant_subscriptions for select to authenticated using(public.is_active_pilot_operator());
create policy tenant_member_read_subscription on licensing.tenant_subscriptions for select to authenticated using(tenant_id=public.current_tenant_id());
create policy pilot_operator_read_operators on pilot.platform_operators for select to authenticated using(public.is_active_pilot_operator());
create policy pilot_operator_manage_invitations on iam.tenant_invitations for all to authenticated using(public.is_active_pilot_operator()) with check(public.is_active_pilot_operator());

-- The API verifies the caller's Supabase JWT and Pilot registry membership first.
-- This RPC is restricted to service_role; it independently verifies the supplied actor is an active Pilot operator.
create or replace function public.pilot_create_tenant(
 p_actor_id uuid, p_legal_name text, p_slug text, p_package_code text, p_country_code char(2) default 'FR'
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_tenant_id uuid; v_package_id uuid;
begin
 if not exists(select 1 from pilot.platform_operators po where po.user_id=p_actor_id and po.is_active) then
   raise exception 'not_authorized' using errcode='42501';
 end if;
 if length(trim(p_legal_name))<2 or p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' then
   raise exception 'invalid_tenant_input' using errcode='22023';
 end if;
 select id into v_package_id from licensing.packages where code=p_package_code and is_active;
 if v_package_id is null then raise exception 'package_not_found' using errcode='22023'; end if;
 insert into pilot.tenants(legal_name,slug,country_code,status) values(trim(p_legal_name),p_slug,upper(p_country_code),'active') returning id into v_tenant_id;
 insert into licensing.tenant_subscriptions(tenant_id,package_id,status) values(v_tenant_id,v_package_id,'active');
 insert into configuration.tenant_settings(tenant_id,settings) values(v_tenant_id,'{}'::jsonb);
 insert into audit.events(tenant_id,actor_user_id,action,resource_type,resource_id)
 values(v_tenant_id,p_actor_id,'tenant.created','tenant',v_tenant_id::text);
 return v_tenant_id;
end $$;
revoke all on function public.pilot_create_tenant(uuid,text,text,text,char) from public, anon, authenticated;
grant execute on function public.pilot_create_tenant(uuid,text,text,text,char) to service_role;

-- Derive tenant context from the active membership, not a client-editable JWT claim.
create or replace function public.current_tenant_id()
returns uuid language sql stable security definer set search_path = '' as $$
 select m.tenant_id from iam.tenant_memberships m
 where m.user_id=(select auth.uid()) and m.status='active'
 order by m.created_at asc limit 1
$$;

-- Activate invited memberships only after the invited user confirms their email.
create or replace function public.activate_cng_membership_after_email_confirmation()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
 if new.email_confirmed_at is not null and old.email_confirmed_at is null then
   update iam.tenant_memberships set status='active'
   where user_id=new.id and status='invited';
 end if;
 return new;
end $$;
drop trigger if exists trg_cng_activate_membership on auth.users;
create trigger trg_cng_activate_membership after update of email_confirmed_at on auth.users
for each row execute function public.activate_cng_membership_after_email_confirmation();

-- Invitation dispatch is delegated to Supabase Auth by the trusted backend.
