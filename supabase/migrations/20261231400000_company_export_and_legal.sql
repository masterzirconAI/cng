-- A company can take all its data away, and visitors can read who publishes the service.

-- Every table with a tenant_id is exported, so that a new module is never forgotten. Left out: exchanges with agents and
-- notifications, private to each person, technical traces, and the search index, made again from the documents.
create function private.exported_tables() returns table (name text, relation regclass, keys text)
language sql stable security definer set search_path = '' as $$
  select n.nspname || '.' || c.relname, c.oid::regclass,
    (select string_agg(format('t.%I', a.attname), ', ' order by array_position(i.indkey::int[], a.attnum::int))
     from pg_catalog.pg_index i join pg_catalog.pg_attribute a on a.attrelid = c.oid and a.attnum = any (i.indkey) where i.indrelid = c.oid and i.indisprimary)
  from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    join pg_catalog.pg_attribute t on t.attrelid = c.oid and t.attname = 'tenant_id' and not t.attisdropped
  where c.relkind = 'r' and n.nspname in ('platform', 'iam', 'licensing', 'core', 'hr', 'time_tracking', 'finance', 'procurement', 'documents', 'workflow', 'audit', 'payroll', 'crm', 'inventory', 'projects', 'billing', 'reports')
    and n.nspname || '.' || c.relname not in ('platform.api_usage', 'core.notifications', 'documents.passages', 'documents.passage_index')
$$;

-- An export holds salaries and contracts: it takes every right on the whole company, not only its administration.
create function private.require_export(p_tenant uuid, p_actor uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  if private.is_api_key(p_actor) or exists (select 1 from iam.permissions p where not private.has_permission(p_tenant, p_actor, p.code)) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

create function core.start_export(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_export(p_tenant, p_actor);
  perform private.log(p_tenant, p_actor, 'company.exported', 'tenant', p_tenant);
  return (select jsonb_build_object('tables', jsonb_agg(name order by name) || '["platform.tenants", "iam.people", "documents.signature_signers", "finance.bank_matches", "billing.counters"]',
    'company', (select legal_name from platform.tenants where id = p_tenant)) from private.exported_tables());
end $$;

create function core.export_rows(p_tenant uuid, p_actor uuid, p_table text, p_offset integer, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare x record; v_rows jsonb;
begin
  perform private.require_export(p_tenant, p_actor);
  case p_table
    when 'platform.tenants' then select jsonb_agg(to_jsonb(t)) into v_rows from platform.tenants t where t.id = p_tenant and p_offset = 0;
    when 'iam.people' then
      select jsonb_agg(to_jsonb(q)) into v_rows from (
        select m.user_id, u.email, p.full_name, p.phone from iam.tenant_memberships m join auth.users u on u.id = m.user_id left join iam.profiles p on p.user_id = m.user_id
        where m.tenant_id = p_tenant order by m.user_id offset p_offset limit p_limit) q;
    when 'documents.signature_signers' then
      select jsonb_agg(to_jsonb(q) - 'code_hash') into v_rows from (
        select s.* from documents.signature_signers s join documents.signature_requests r on r.id = s.request_id where r.tenant_id = p_tenant order by s.id offset p_offset limit p_limit) q;
    when 'finance.bank_matches' then
      select jsonb_agg(to_jsonb(q)) into v_rows from (
        select m.* from finance.bank_matches m join finance.bank_lines l on l.id = m.bank_line_id where l.tenant_id = p_tenant order by m.journal_line_id offset p_offset limit p_limit) q;
    when 'billing.counters' then
      select jsonb_agg(to_jsonb(q)) into v_rows from (
        select c.* from billing.counters c join core.entities e on e.id = c.entity_id where e.tenant_id = p_tenant order by c.entity_id, c.kind, c.year offset p_offset limit p_limit) q;
    else
      select * into x from private.exported_tables() where name = p_table;
      if x.name is null then raise exception 'Table introuvable.' using errcode = 'P0002'; end if;
      -- Fingerprints of links and codes open nothing, but have no use elsewhere.
      execute format('select jsonb_agg(q.r) from (select to_jsonb(t) - array[''token_hash'', ''code_hash''] as r from %s t where t.tenant_id = $1 order by %s offset $2 limit $3) q', x.relation, coalesce(x.keys, 't.ctid'))
        into v_rows using p_tenant, p_offset, p_limit;
  end case;
  return coalesce(v_rows, '[]');
end $$;

create function core.export_files(p_tenant uuid, p_actor uuid, p_after uuid, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_export(p_tenant, p_actor);
  return (select coalesce(jsonb_agg(to_jsonb(q) order by q.id), '[]') from (
    select v.id, v.document_id, v.version_number as version, v.file_name, v.file_size, v.storage_path as storage_key, v.storage_provider as provider, v.checksum_sha256 as checksum
    from documents.document_versions v where v.tenant_id = p_tenant and v.status = 'stored' and (p_after is null or v.id > p_after) order by v.id limit p_limit) q);
end $$;

revoke all on function private.exported_tables(), private.require_export(uuid, uuid), core.start_export(uuid, uuid), core.export_rows(uuid, uuid, text, integer, integer), core.export_files(uuid, uuid, uuid, integer) from public, anon, authenticated;
grant execute on function core.start_export(uuid, uuid), core.export_rows(uuid, uuid, text, integer, integer), core.export_files(uuid, uuid, uuid, integer) to service_role;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('legal.publisher', 'platform', 'Mentions légales', 1, 'Éditeur (nom, forme et capital)', 'Affiché sur la page publique « Mentions légales ». La loi l''exige avant toute mise en ligne.', 'text', '""', null, 200),
  ('legal.address', 'platform', 'Mentions légales', 2, 'Adresse du siège', '', 'text', '""', null, 300),
  ('legal.registration', 'platform', 'Mentions légales', 3, 'Numéro SIREN, RCS et TVA', '', 'text', '""', null, 200),
  ('legal.director', 'platform', 'Mentions légales', 4, 'Directeur de la publication', '', 'text', '""', null, 200),
  ('legal.contact', 'platform', 'Mentions légales', 5, 'Contact (e-mail et téléphone)', '', 'text', '""', null, 200),
  ('legal.privacy_contact', 'platform', 'Mentions légales', 6, 'Contact pour les données personnelles', 'Le délégué à la protection des données, ou la personne qui répond aux demandes.', 'text', '""', null, 200),
  ('legal.host', 'platform', 'Mentions légales', 7, 'Hébergeur (nom, adresse, téléphone)', '', 'text', '""', null, 300);
