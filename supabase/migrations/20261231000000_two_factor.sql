-- Two-factor authentication. Supabase Auth keeps the factors and proves each sign-in (`aal2` in the token).
-- Someone who has a factor must always use it. The Pilot and each company decide whether it is compulsory.

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('security.mfa_operators', 'platform', 'Sécurité', 1, 'Double authentification obligatoire pour l''équipe CNG', 'Activez d''abord la vôtre dans Mon compte. Recommandé avant la mise en ligne.', 'boolean', 'false', null, null),
  ('security.mfa_required', 'tenant', 'Sécurité', 2, 'Double authentification obligatoire', 'Chaque personne devra l''activer dans Mon compte pour ouvrir l''entreprise. Les clés d''API ne sont pas concernées.', 'boolean', 'false', null, null);

-- iam.access says whether the company asks for it: the API then checks the token.
do $$ declare v text := pg_get_functiondef('iam.access'::regproc); v_from text := 'return jsonb_build_object(''permissions'', v_all,'; begin
  if position(v_from in v) = 0 then raise exception 'iam.access has changed'; end if;
  execute replace(v, v_from, 'return jsonb_build_object(''mfa_required'', private.setting_on(p_tenant, ''security.mfa_required'') and not private.is_api_key(p_actor), ''permissions'', v_all,');
end $$;

-- The same rules for whoever reads the tables directly with their token, without the API.
create function private.mfa_done() returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(auth.jwt() ->> 'aal', '') = 'aal2' or not exists (select 1 from auth.mfa_factors where user_id = auth.uid() and status = 'verified')
$$;
create function private.tenants_closed_without_mfa() returns setof uuid language sql stable security definer set search_path = '' as $$
  select m.tenant_id from iam.tenant_memberships m where m.user_id = auth.uid() and coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' and not private.is_api_key(auth.uid())
    and private.setting_on(m.tenant_id, 'security.mfa_required')
$$;
do $$ declare t record; begin
  for t in select c.oid::regclass as name, exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped) as by_tenant
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where c.relkind = 'r' and c.relrowsecurity and n.nspname in ('platform', 'iam', 'licensing', 'audit', 'billing', 'core') and has_table_privilege('authenticated', c.oid, 'select') loop
    execute format('create policy two_factor on %s as restrictive for select to authenticated using ((select private.mfa_done())%s)', t.name,
      case when t.by_tenant then ' and (tenant_id is null or tenant_id not in (select private.tenants_closed_without_mfa()))' else '' end);
  end loop;
end $$;
revoke all on function private.mfa_done(), private.tenants_closed_without_mfa() from public, anon;
grant execute on function private.mfa_done(), private.tenants_closed_without_mfa() to authenticated;

-- A lost telephone: the Pilot removes the factors after checking who is asking.
create function iam.account_to_unlock(p_actor uuid, p_email text) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_user uuid := (select id from auth.users where lower(email) = lower(p_email));
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  if v_user = p_actor then raise exception 'Un autre administrateur CNG doit le faire pour vous.'; end if;
  if v_user is null or not exists (select 1 from auth.mfa_factors where user_id = v_user) then raise exception 'Ce compte n''a pas de double authentification.'; end if;
  insert into audit.events (actor_user_id, action, resource_type, resource_id) values (p_actor, 'account.mfa_removed', 'account', v_user::text);
  return v_user;
end $$;
revoke all on function iam.account_to_unlock(uuid, text) from public, anon, authenticated;
grant execute on function iam.account_to_unlock(uuid, text) to service_role;
