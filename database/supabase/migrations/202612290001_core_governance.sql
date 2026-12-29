-- CNG Sprint 0: baseline governance model.
-- Apply only to a disposable/local project until reviewed for the target Supabase environment.
create schema if not exists pilot;
create schema if not exists iam;
create schema if not exists licensing;
create schema if not exists configuration;
create schema if not exists audit;

create table if not exists pilot.tenants (
  id uuid primary key default gen_random_uuid(),
  legal_name text not null,
  slug text not null unique,
  status text not null default 'pending' check (status in ('pending','active','suspended','closed')),
  country_code char(2) not null default 'FR',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists iam.tenant_memberships (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pilot.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('tenant_admin','manager','employee','finance','hr')),
  status text not null default 'invited' check (status in ('invited','active','suspended')),
  created_at timestamptz not null default now(),
  unique (tenant_id, user_id)
);

create table if not exists licensing.packages (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null,
  max_users integer,
  is_active boolean not null default true,
  feature_flags jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

insert into licensing.packages (code, name, max_users)
values ('starter','Starter',10), ('medium','Medium',50), ('enterprise','Enterprise',null)
on conflict (code) do nothing;

create table if not exists licensing.tenant_subscriptions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pilot.tenants(id) on delete cascade,
  package_id uuid not null references licensing.packages(id),
  status text not null default 'trial' check (status in ('trial','active','suspended','expired')),
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists configuration.tenant_settings (
  tenant_id uuid primary key references pilot.tenants(id) on delete cascade,
  settings jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists audit.events (
  id bigint generated always as identity primary key,
  tenant_id uuid references pilot.tenants(id) on delete set null,
  actor_user_id uuid,
  action text not null,
  resource_type text not null,
  resource_id text,
  metadata jsonb not null default '{}'::jsonb,
  occurred_at timestamptz not null default now()
);
create index if not exists ix_memberships_user on iam.tenant_memberships(user_id);
create index if not exists ix_subscriptions_tenant on licensing.tenant_subscriptions(tenant_id);
create index if not exists ix_audit_tenant_time on audit.events(tenant_id, occurred_at desc);

-- Tenant context comes from a verified JWT app_metadata claim populated by trusted provisioning.
create or replace function public.current_tenant_id()
returns uuid
language sql stable
as $$
  select nullif(auth.jwt() -> 'app_metadata' ->> 'tenant_id', '')::uuid
$$;

alter table iam.tenant_memberships enable row level security;
alter table configuration.tenant_settings enable row level security;
alter table audit.events enable row level security;

-- Initial tenant-scoped read policies only. Writes must go through trusted backend flows.
create policy memberships_read_own_tenant on iam.tenant_memberships
  for select to authenticated using (tenant_id = public.current_tenant_id() and user_id = auth.uid());
create policy tenant_settings_read_own_tenant on configuration.tenant_settings
  for select to authenticated using (tenant_id = public.current_tenant_id());
create policy audit_read_own_tenant on audit.events
  for select to authenticated using (tenant_id = public.current_tenant_id());

-- NOTE: pilot access policies, trusted provisioning functions, JWT claim issuance,
-- write policies and cross-tenant isolation tests are intentionally deferred to Sprint 1.
