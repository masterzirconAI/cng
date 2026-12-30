-- General ledger, for each legal entity: French chart of accounts, journals, fiscal years, entries, matching and FEC.
-- An entry is a draft, then posted. A posted entry has a number and never changes: it is corrected by another one.

revoke all on all tables in schema finance from anon, authenticated;

alter table finance.fiscal_years
  add column entity_id uuid not null, add column locked_until date, add column closed_at timestamptz,
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id),
  add check (status in ('open', 'closed')), add check (locked_until between starts_on and ends_on),
  drop constraint fiscal_years_tenant_id_code_key, add unique (entity_id, code), add unique (entity_id, starts_on);
create index on finance.fiscal_years (tenant_id, entity_id);

alter table finance.journal_entries
  drop constraint journal_entries_tenant_id_entry_number_key, drop column entry_number,
  add column entry_number integer, add column entity_id uuid not null, add column piece_ref text not null default '', add column piece_date date,
  add column source_type text, add column source_id uuid, add column created_by uuid references auth.users(id) on delete set null,
  add column posted_by uuid references auth.users(id) on delete set null, add column posted_at timestamptz, add column created_at timestamptz not null default now(),
  add foreign key (tenant_id, entity_id) references core.entities (tenant_id, id),
  add check (status in ('draft', 'posted')), add check ((status = 'posted') = (entry_number is not null)),
  add unique (fiscal_year_id, entry_number), add unique (source_type, source_id);
create index on finance.journal_entries (tenant_id, entity_id, entry_date);
create index on finance.journal_entries (tenant_id, journal_id);

alter table finance.journal_lines
  add column position integer not null, add column label text not null default '', add column aux_code text not null default '', add column aux_name text not null default '',
  add column match_ref uuid,        -- the invoice or expense that this line opens or settles
  add column letter integer, add column lettered_on date, add check (debit + credit > 0);
create index on finance.journal_lines (tenant_id, account_id);
create index on finance.journal_lines (match_ref) where match_ref is not null;

-- Chart of accounts and journals, shared by the entities of a company ---------------------------

create function private.create_ledger_setup(p_tenant uuid) returns void language sql set search_path = '' as $$
  insert into finance.accounts (tenant_id, code, name, account_type) select p_tenant, * from (values
    ('101000', 'Capital', 'equity'), ('106000', 'Réserves', 'equity'), ('110000', 'Report à nouveau - solde créditeur', 'equity'),
    ('119000', 'Report à nouveau - solde débiteur', 'equity'), ('120000', 'Résultat de l''exercice - bénéfice', 'equity'), ('129000', 'Résultat de l''exercice - perte', 'equity'),
    ('164000', 'Emprunts auprès des établissements de crédit', 'liability'), ('205000', 'Concessions, brevets, licences, logiciels', 'asset'),
    ('215000', 'Installations techniques, matériel et outillage', 'asset'), ('218000', 'Autres immobilisations corporelles', 'asset'), ('281000', 'Amortissements des immobilisations corporelles', 'asset'),
    ('370000', 'Stocks de marchandises', 'asset'), ('401000', 'Fournisseurs', 'liability'), ('404000', 'Fournisseurs d''immobilisations', 'liability'),
    ('408000', 'Fournisseurs - Factures non parvenues', 'liability'), ('411000', 'Clients', 'asset'), ('418000', 'Clients - Produits non encore facturés', 'asset'),
    ('419000', 'Clients créditeurs', 'liability'), ('421000', 'Personnel - Rémunérations dues', 'liability'), ('428600', 'Personnel - Autres charges à payer', 'liability'),
    ('431000', 'Sécurité sociale', 'liability'), ('445510', 'TVA à décaisser', 'liability'), ('445620', 'TVA sur immobilisations', 'asset'),
    ('445660', 'TVA sur autres biens et services', 'asset'), ('445670', 'Crédit de TVA à reporter', 'asset'), ('445710', 'TVA collectée', 'liability'),
    ('455000', 'Associés - Comptes courants', 'liability'), ('471000', 'Compte d''attente', 'liability'), ('512000', 'Banques', 'asset'), ('530000', 'Caisse', 'asset'),
    ('601000', 'Achats stockés - Matières premières et fournitures', 'expense'), ('604000', 'Achats d''études et prestations de services', 'expense'),
    ('606000', 'Achats non stockés de matières et fournitures', 'expense'), ('607000', 'Achats de marchandises', 'expense'), ('611000', 'Sous-traitance générale', 'expense'),
    ('613000', 'Locations', 'expense'), ('615000', 'Entretien et réparations', 'expense'), ('616000', 'Primes d''assurances', 'expense'), ('622600', 'Honoraires', 'expense'),
    ('623000', 'Publicité, publications, relations publiques', 'expense'), ('625100', 'Voyages et déplacements', 'expense'), ('625600', 'Missions', 'expense'),
    ('625700', 'Réceptions', 'expense'), ('626000', 'Frais postaux et de télécommunications', 'expense'), ('627000', 'Services bancaires et assimilés', 'expense'),
    ('635000', 'Autres impôts, taxes et versements assimilés', 'expense'), ('641000', 'Rémunérations du personnel', 'expense'),
    ('645000', 'Cotisations de sécurité sociale et de prévoyance', 'expense'), ('658000', 'Pénalités et autres charges', 'expense'), ('661000', 'Charges d''intérêts', 'expense'),
    ('681000', 'Dotations aux amortissements, dépréciations et provisions', 'expense'), ('695000', 'Impôts sur les bénéfices', 'expense'),
    ('706000', 'Prestations de services', 'income'), ('707000', 'Ventes de marchandises', 'income'), ('708500', 'Ports et frais accessoires facturés', 'income'),
    ('758000', 'Indemnités et autres produits', 'income'), ('768000', 'Autres produits financiers', 'income')) a
  on conflict (tenant_id, code) do nothing;
  insert into finance.journals (tenant_id, code, name, journal_type) select p_tenant, * from (values
    ('AN', 'À-nouveaux', 'opening'), ('VT', 'Ventes', 'sales'), ('AC', 'Achats', 'purchases'), ('BQ', 'Banque', 'bank'), ('CA', 'Caisse', 'cash'),
    ('OD', 'Opérations diverses', 'general')) j
  on conflict (tenant_id, code) do nothing;
$$;
create function private.create_ledger() returns trigger language plpgsql security definer set search_path = '' as $$
begin perform private.create_ledger_setup(new.id); return new; end $$;
create trigger create_ledger after insert on platform.tenants for each row execute function private.create_ledger();
select private.create_ledger_setup(id) from platform.tenants;

-- What is posted stays ----------------------------------------------------------------------------

create function private.protect_entry() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status = 'posted' then raise exception 'Une écriture validée ne peut plus être modifiée.'; end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger protect_entry before update or delete on finance.journal_entries for each row execute function private.protect_entry();
create function private.protect_journal_line() returns trigger language plpgsql set search_path = '' as $$
begin
  if exists (select 1 from finance.journal_entries where id = case when tg_op = 'INSERT' then new.journal_entry_id else old.journal_entry_id end and status = 'posted') then
    -- Matching is not part of the entry.
    if tg_op <> 'UPDATE' or to_jsonb(new) - '{letter,lettered_on}'::text[] <> to_jsonb(old) - '{letter,lettered_on}'::text[] then
      raise exception 'Une écriture validée ne peut plus être modifiée.';
    end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger protect_line before insert or update or delete on finance.journal_lines for each row execute function private.protect_journal_line();

-- 1 → AAA, 2 → AAB…
create function private.letter_code(n integer) returns text language sql immutable set search_path = '' as $$
  select case when n > 0 then chr(65 + ((n - 1) / 676) % 26) || chr(65 + ((n - 1) / 26) % 26) || chr(65 + (n - 1) % 26) end
    || case when n > 17576 then ((n - 1) / 17576)::text else '' end
$$;

-- One writer at a time in the ledger of an entity.
create function private.lock_ledger(p_tenant uuid, p_actor uuid, p_entity uuid, p_permission text) returns void language plpgsql set search_path = '' as $$
begin
  perform private.require_right(p_tenant, p_actor, p_permission, 'finance', p_entity);
  perform 1 from core.entities where tenant_id = p_tenant and id = p_entity for update;
  if not found then raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
end $$;

create function private.open_year(p_entity uuid, p_date date) returns finance.fiscal_years language sql stable set search_path = '' as $$
  select * from finance.fiscal_years where entity_id = p_entity and p_date between starts_on and ends_on and status = 'open' and p_date > coalesce(locked_until, starts_on - 1)
$$;

create function finance.ledger_setup(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'finance.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return jsonb_build_object(
    'accounts', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'is_active', is_active) order by code), '[]') from finance.accounts where tenant_id = p_tenant),
    'journals', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name) order by code), '[]') from finance.journals where tenant_id = p_tenant),
    'years', (select coalesce(jsonb_agg(jsonb_build_object('id', y.id, 'entity_id', y.entity_id, 'code', y.code, 'starts_on', y.starts_on, 'ends_on', y.ends_on, 'status', y.status,
        'locked_until', y.locked_until, 'drafts', (select count(*) from finance.journal_entries e where e.fiscal_year_id = y.id and e.status = 'draft'),
        'posted', (select count(*) from finance.journal_entries e where e.fiscal_year_id = y.id and e.status = 'posted'),
        'can_manage', private.has_permission(p_tenant, p_actor, 'finance.manage', y.entity_id), 'can_post', private.has_permission(p_tenant, p_actor, 'finance.post', y.entity_id)) order by y.starts_on desc), '[]')
      from finance.fiscal_years y where y.tenant_id = p_tenant and private.has_permission(p_tenant, p_actor, 'finance.read', y.entity_id)));
end $$;

-- The code of an account never changes.
create function finance.save_account(p_tenant uuid, p_actor uuid, p_id uuid, p_code text, p_name text, p_is_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id;
begin
  perform private.require_right(p_tenant, p_actor, 'finance.manage', 'finance');
  if p_id is null then
    if exists (select 1 from finance.accounts where tenant_id = p_tenant and code = p_code) then raise exception 'Ce compte existe déjà.'; end if;
    insert into finance.accounts (tenant_id, code, name, is_active, account_type) values (p_tenant, p_code, p_name, p_is_active,
      case left(p_code, 1) when '1' then case when p_code like '16%' then 'liability' else 'equity' end when '4' then 'liability' when '6' then 'expense' when '7' then 'income' else 'asset' end)
    returning id into v_id;
  else
    update finance.accounts set name = p_name, is_active = p_is_active where tenant_id = p_tenant and id = p_id and code = p_code;
    if not found then raise exception 'Le numéro d''un compte ne change pas.'; end if;
  end if;
  perform private.log(p_tenant, p_actor, 'account.saved', 'account', v_id, jsonb_build_object('name', p_code || ' ' || p_name));
  return v_id;
end $$;

create function finance.create_year(p_tenant uuid, p_actor uuid, p_entity uuid, p_code text, p_starts_on date, p_ends_on date) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_last date;
begin
  perform private.lock_ledger(p_tenant, p_actor, p_entity, 'finance.post');
  if p_ends_on < p_starts_on or p_ends_on > p_starts_on + interval '24 months' then raise exception 'Un exercice dure au plus 24 mois.'; end if;
  select max(ends_on) into v_last from finance.fiscal_years where entity_id = p_entity;
  if p_starts_on <> v_last + 1 then raise exception 'L''exercice doit commencer le %, juste après le précédent.', to_char(v_last + 1, 'DD/MM/YYYY'); end if;
  if exists (select 1 from finance.fiscal_years where entity_id = p_entity and code = p_code) then raise exception 'Ce nom est déjà utilisé.'; end if;
  insert into finance.fiscal_years (tenant_id, entity_id, code, starts_on, ends_on) values (p_tenant, p_entity, p_code, p_starts_on, p_ends_on) returning id into v_id;
  perform private.log(p_tenant, p_actor, 'fiscal_year.created', 'fiscal_year', v_id, jsonb_build_object('name', p_code));
  return v_id;
end $$;

-- Entries -----------------------------------------------------------------------------------------

create function private.write_lines(p_tenant uuid, p_entry uuid, p_lines jsonb) returns void language plpgsql set search_path = '' as $$
declare v_missing text; v_debit numeric; v_credit numeric;
begin
  select string_agg(distinct x ->> 'account', ', ') into v_missing from jsonb_array_elements(p_lines) x
    where not exists (select 1 from finance.accounts where tenant_id = p_tenant and code = x ->> 'account');
  if v_missing is not null then raise exception 'Compte inconnu : %.', v_missing; end if;
  insert into finance.journal_lines (tenant_id, journal_entry_id, position, account_id, debit, credit, label, aux_code, aux_name, match_ref)
  select p_tenant, p_entry, n, a.id, coalesce((x ->> 'debit')::numeric, 0), coalesce((x ->> 'credit')::numeric, 0), coalesce(x ->> 'label', ''),
    coalesce(x ->> 'aux_code', ''), coalesce(x ->> 'aux_name', ''), (x ->> 'ref')::uuid
  from jsonb_array_elements(p_lines) with ordinality t(x, n) join finance.accounts a on a.tenant_id = p_tenant and a.code = x ->> 'account'
  where coalesce((x ->> 'debit')::numeric, 0) + coalesce((x ->> 'credit')::numeric, 0) > 0;
  select sum(debit), sum(credit) into v_debit, v_credit from finance.journal_lines where journal_entry_id = p_entry;
  if v_debit is null then raise exception 'Une écriture comporte au moins deux lignes.'; end if;
  if v_debit <> v_credit then raise exception 'L''écriture n''est pas équilibrée : débit %, crédit %.', v_debit, v_credit; end if;
end $$;

create function private.lock_entry(p_tenant uuid, p_actor uuid, p_id uuid, p_permission text) returns finance.journal_entries language plpgsql set search_path = '' as $$
declare e finance.journal_entries;
begin
  select * into e from finance.journal_entries where tenant_id = p_tenant and id = p_id;
  if e.id is null or not private.has_permission(p_tenant, p_actor, 'finance.read', e.entity_id) then raise exception 'Écriture introuvable.' using errcode = 'P0002'; end if;
  perform private.lock_ledger(p_tenant, p_actor, e.entity_id, p_permission);
  select * into e from finance.journal_entries where id = p_id for update;
  if e.id is null then raise exception 'Écriture introuvable.' using errcode = 'P0002'; end if;
  return e;
end $$;

create function finance.save_entry(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_journal uuid, p_date date, p_piece_ref text, p_description text, p_lines jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare e finance.journal_entries; y finance.fiscal_years; v_id uuid := p_id; v_lines jsonb := p_lines;
begin
  if p_id is not null then e := private.lock_entry(p_tenant, p_actor, p_id, 'finance.manage'); end if;
  perform private.lock_ledger(p_tenant, p_actor, p_entity, 'finance.manage');
  if e.entity_id <> p_entity then raise exception 'Une écriture ne change pas de société.'; end if;
  if not exists (select 1 from finance.journals where tenant_id = p_tenant and id = p_journal and journal_type <> 'opening') then raise exception 'Journal introuvable.' using errcode = 'P0002'; end if;
  y := private.open_year(p_entity, p_date);
  if y.id is null then raise exception 'Cette date n''est pas dans une période ouverte.'; end if;
  if exists (select 1 from jsonb_array_elements(p_lines) x join finance.accounts a on a.tenant_id = p_tenant and a.code = x ->> 'account' where not a.is_active) then
    raise exception 'Un des comptes est inactif.';
  end if;
  if p_id is null then
    insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, created_by)
    values (p_tenant, p_entity, p_journal, y.id, p_date, p_piece_ref, p_date, p_description, p_actor) returning id into v_id;
  else
    -- Fails on a posted entry. The link of a line with its invoice is kept when its account and third party are.
    update finance.journal_entries set journal_id = p_journal, fiscal_year_id = y.id, entry_date = p_date, piece_ref = p_piece_ref, description = p_description where id = p_id;
    select jsonb_agg(x || jsonb_build_object('ref', (select l.match_ref from finance.journal_lines l join finance.accounts a on a.id = l.account_id
      where l.journal_entry_id = p_id and a.code = x ->> 'account' and l.aux_code = x ->> 'aux_code' limit 1)) order by n) into v_lines
    from jsonb_array_elements(p_lines) with ordinality t(x, n);
    delete from finance.journal_lines where journal_entry_id = p_id;
  end if;
  perform private.write_lines(p_tenant, v_id, v_lines);
  return v_id;
end $$;

create function finance.delete_entry(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_entry(p_tenant, p_actor, p_id, 'finance.manage');
  delete from finance.journal_lines where journal_entry_id = p_id;
  delete from finance.journal_entries where id = p_id;
end $$;

-- Gives posted entries their final number, in the order of their dates. Lines that settle an invoice are matched with it.
create function private.post(p_tenant uuid, p_actor uuid, p_year uuid, p_ids uuid[]) returns integer language plpgsql set search_path = '' as $$
declare v_last integer; v_count integer; v_entity uuid; r record;
begin
  select coalesce(max(entry_number), 0) into v_last from finance.journal_entries where fiscal_year_id = p_year;
  update finance.journal_entries e set status = 'posted', entry_number = v_last + x.n, posted_by = p_actor, posted_at = now()
  from (select id, row_number() over (order by entry_date, created_at, id) as n from finance.journal_entries where fiscal_year_id = p_year and id = any (p_ids) and status = 'draft') x
  where e.id = x.id;
  get diagnostics v_count = row_count;
  select entity_id into v_entity from finance.fiscal_years where id = p_year;
  for r in select l.match_ref, l.account_id from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id
      where l.match_ref in (select match_ref from finance.journal_lines where journal_entry_id = any (p_ids)) and l.letter is null
      group by 1, 2 having sum(l.debit) = sum(l.credit) and bool_and(e.status = 'posted') loop
    perform private.letter_lines(v_entity, array(select id from finance.journal_lines where match_ref = r.match_ref and account_id = r.account_id and letter is null));
  end loop;
  return v_count;
end $$;

create function private.letter_lines(p_entity uuid, p_lines uuid[]) returns void language sql set search_path = '' as $$
  update finance.journal_lines set lettered_on = billing.today(), letter = (select coalesce(max(l.letter), 0) + 1
    from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id where e.entity_id = p_entity) where id = any (p_lines)
$$;

-- Posts the given drafts, or every draft of the year up to a date.
create function finance.post_entries(p_tenant uuid, p_actor uuid, p_year uuid, p_ids uuid[], p_until date) returns integer
language plpgsql security definer set search_path = '' as $$
declare y finance.fiscal_years; v_ids uuid[]; v_count integer;
begin
  select * into y from finance.fiscal_years where tenant_id = p_tenant and id = p_year;
  if y.id is null then raise exception 'Exercice introuvable.' using errcode = 'P0002'; end if;
  perform private.lock_ledger(p_tenant, p_actor, y.entity_id, 'finance.post');
  select * into y from finance.fiscal_years where id = p_year;
  if y.status <> 'open' then raise exception 'Cet exercice est clos.'; end if;
  select array_agg(id) into v_ids from finance.journal_entries where fiscal_year_id = p_year and status = 'draft'
    and case when p_ids is null then entry_date <= p_until else id = any (p_ids) end;
  if v_ids is null then raise exception 'Aucun brouillon à valider.'; end if;
  if exists (select 1 from finance.journal_entries where id = any (v_ids) and entry_date <= y.locked_until) then raise exception 'Cette période est verrouillée.'; end if;
  v_count := private.post(p_tenant, p_actor, p_year, v_ids);
  perform private.log(p_tenant, p_actor, 'entries.posted', 'fiscal_year', p_year, jsonb_build_object('name', y.code, 'count', v_count));
  return v_count;
end $$;

-- A draft that cancels a posted entry.
create function finance.reverse_entry(p_tenant uuid, p_actor uuid, p_id uuid, p_date date) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e finance.journal_entries := private.lock_entry(p_tenant, p_actor, p_id, 'finance.manage'); y finance.fiscal_years; v_id uuid; v_journal text;
begin
  if e.status <> 'posted' then raise exception 'Un brouillon se modifie ou se supprime.'; end if;
  select journal_type into v_journal from finance.journals where id = e.journal_id;
  if v_journal = 'opening' then raise exception 'Les à-nouveaux ne s''annulent pas.'; end if;
  if exists (select 1 from finance.journal_entries where source_type = 'reversal' and source_id = p_id) then raise exception 'Cette écriture est déjà annulée.'; end if;
  if p_date < e.entry_date then raise exception 'L''annulation ne peut pas précéder l''écriture.'; end if;
  y := private.open_year(e.entity_id, p_date);
  if y.id is null then raise exception 'Cette date n''est pas dans une période ouverte.'; end if;
  insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, source_type, source_id, created_by)
  values (p_tenant, e.entity_id, e.journal_id, y.id, p_date, e.piece_ref, e.piece_date, 'Annulation : ' || e.description, 'reversal', p_id, p_actor) returning id into v_id;
  insert into finance.journal_lines (tenant_id, journal_entry_id, position, account_id, debit, credit, label, aux_code, aux_name)
  select p_tenant, v_id, position, account_id, credit, debit, label, aux_code, aux_name from finance.journal_lines where journal_entry_id = p_id;
  return v_id;
end $$;

-- Entries made from the other modules -----------------------------------------------------------------

create function private.line(p_account text, p_debit numeric, p_credit numeric, p_aux_code text default '', p_aux_name text default '', p_ref uuid default null) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object('account', p_account, 'debit', p_debit, 'credit', p_credit, 'aux_code', p_aux_code, 'aux_name', p_aux_name, 'ref', p_ref)
$$;

create function private.accounting_events(p_entity uuid) returns table (source_type text, source_id uuid, journal text, event_date date, piece_ref text, description text, lines jsonb)
language sql stable set search_path = '' as $$
  with sale as (
    select d.*, 'C' || upper(left(replace(d.customer_id::text, '-', ''), 10)) as aux, d.customer ->> 'name' as who, coalesce(d.source_id, d.id) as ref
    from billing.documents d where d.entity_id = p_entity and d.kind in ('invoice', 'credit_note') and d.status = 'issued'
  ), paid as (
    select p.*, s.number, s.aux, s.who, case when p.method = 'cash' then '530000' else '512000' end as bank, case when p.method = 'cash' then 'CA' else 'BQ' end as journal
    from billing.payments p join sale s on s.id = p.invoice_id and s.kind = 'invoice'
  ), purchase as (
    select i.*, s.code as aux, s.legal_name as who,
      -- A first choice, to review in the draft.
      case when exists (select 1 from procurement.purchase_order_lines l where l.purchase_order_id = i.purchase_order_id and l.product_id is not null) then '607000' else '606000' end as account
    from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id where i.entity_id = p_entity and i.status in ('approved', 'paid')
  ), expense as (
    select x.*, e.employee_number as aux, e.first_name || ' ' || e.last_name as who from finance.expenses x join hr.employees e on e.id = x.employee_id
    where e.entity_id = p_entity and x.status in ('approved', 'reimbursed')
  )
  -- The invoice of a quote has the quote as its source: only a credit note refers to another invoice.
  select 'invoice', id, 'VT', issue_date, number, 'Facture ' || who, jsonb_build_array(
      private.line('411000', total_ttc, 0, aux, who, id),
      private.line('706000', 0, (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'service')),
      private.line('707000', 0, (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'goods')),
      private.line('445710', 0, total_vat)) from sale where kind = 'invoice' and total_ttc > 0
  union all select 'credit_note', id, 'VT', issue_date, number, 'Avoir ' || who, jsonb_build_array(
      private.line('706000', (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'service'), 0),
      private.line('707000', (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'goods'), 0),
      private.line('445710', total_vat, 0), private.line('411000', 0, total_ttc, aux, who, ref)) from sale where kind = 'credit_note' and total_ttc > 0
  union all select 'payment', id, journal, paid_on, number, 'Règlement ' || who, jsonb_build_array(
      private.line(bank, amount, 0), private.line('411000', 0, amount, aux, who, invoice_id)) from paid
    where voided_at is null or exists (select 1 from finance.journal_entries where source_type = 'payment' and source_id = paid.id)
  union all select 'payment_voided', id, journal, (voided_at at time zone 'Europe/Paris')::date, number, 'Règlement annulé ' || who, jsonb_build_array(
      private.line('411000', amount, 0, aux, who, invoice_id), private.line(bank, 0, amount)) from paid
    where voided_at is not null and exists (select 1 from finance.journal_entries where source_type = 'payment' and source_id = paid.id)
  union all select 'supplier_invoice', id, 'AC', invoice_date, supplier_invoice_number, 'Facture ' || who, jsonb_build_array(
      private.line(account, total_ht, 0), private.line('445660', total - total_ht, 0), private.line('401000', 0, total, aux, who, id)) from purchase
  union all select 'supplier_payment', id, 'BQ', paid_on, supplier_invoice_number, 'Règlement ' || who, jsonb_build_array(
      private.line('401000', total, 0, aux, who, id), private.line('512000', 0, total)) from purchase where status = 'paid'
  union all select 'expense', id, 'OD', expense_date, 'NF-' || upper(left(id::text, 8)), 'Frais ' || who || ' : ' || description, jsonb_build_array(
      private.line(case category when 'transport' then '625100' when 'mileage' then '625100' when 'supplies' then '606000' when 'meal' then '625700' else '625600' end, amount, 0),
      private.line('428600', 0, amount, aux, who, id)) from expense
  union all select 'expense_reimbursement', id, 'BQ', (reimbursed_at at time zone 'Europe/Paris')::date, 'NF-' || upper(left(id::text, 8)), 'Remboursement ' || who, jsonb_build_array(
      private.line('428600', amount, 0, aux, who, id), private.line('512000', 0, amount)) from expense where status = 'reimbursed'
$$;

-- Creates a draft for each event that has no entry yet. Deleting such a draft makes it come back the next time.
create function finance.import_entries(p_tenant uuid, p_actor uuid, p_entity uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r record; y finance.fiscal_years; v_id uuid; v_created integer := 0; v_skipped integer := 0;
begin
  perform private.lock_ledger(p_tenant, p_actor, p_entity, 'finance.manage');
  if not exists (select 1 from finance.fiscal_years where entity_id = p_entity and status = 'open') then raise exception 'Créez d''abord un exercice.'; end if;
  for r in select v.*, j.id as journal_id from private.accounting_events(p_entity) v join finance.journals j on j.tenant_id = p_tenant and j.code = v.journal
      where not exists (select 1 from finance.journal_entries e where e.source_type = v.source_type and e.source_id = v.source_id) order by v.event_date loop
    y := private.open_year(p_entity, r.event_date);
    if y.id is null then v_skipped := v_skipped + 1; continue; end if;
    insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, source_type, source_id, created_by)
    values (p_tenant, p_entity, r.journal_id, y.id, r.event_date, r.piece_ref, r.event_date, r.description, r.source_type, r.source_id, p_actor) returning id into v_id;
    perform private.write_lines(p_tenant, v_id, r.lines);
    v_created := v_created + 1;
  end loop;
  return jsonb_build_object('created', v_created, 'outside_open_periods', v_skipped);
end $$;

-- Reading -------------------------------------------------------------------------------------------

create function private.readable_year(p_tenant uuid, p_actor uuid, p_id uuid) returns finance.fiscal_years language plpgsql stable set search_path = '' as $$
declare y finance.fiscal_years;
begin
  select * into y from finance.fiscal_years where tenant_id = p_tenant and id = p_id;
  if y.id is null or not private.has_permission(p_tenant, p_actor, 'finance.read', y.entity_id) then raise exception 'Exercice introuvable.' using errcode = 'P0002'; end if;
  return y;
end $$;

create function finance.list_entries(p_tenant uuid, p_actor uuid, p_year uuid, p_status text, p_journal uuid, p_search text, p_offset int, p_limit int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.readable_year(p_tenant, p_actor, p_year);
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.entry_date desc, x.number desc nulls first, x.id), '[]') from (
    select e.id, e.entry_number as number, e.entry_date, e.piece_ref, e.description, e.status, e.source_type, e.journal_id, j.code as journal,
      (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'account', a.code, 'account_name', a.name, 'debit', l.debit, 'credit', l.credit, 'label', l.label,
        'aux_code', l.aux_code, 'aux_name', l.aux_name, 'letter', private.letter_code(l.letter)) order by l.position), '[]')
       from finance.journal_lines l join finance.accounts a on a.id = l.account_id where l.journal_entry_id = e.id) as lines
    from finance.journal_entries e join finance.journals j on j.id = e.journal_id
    where e.fiscal_year_id = p_year and (p_status is null or e.status = p_status) and (p_journal is null or e.journal_id = p_journal)
      and (p_search = '' or strpos(lower(e.description || ' ' || e.piece_ref), lower(p_search)) > 0)
    order by e.entry_date desc, e.entry_number desc nulls first, e.id offset p_offset limit p_limit) x);
end $$;

-- Posted entries only, unless drafts are asked for.
create function finance.trial_balance(p_tenant uuid, p_actor uuid, p_year uuid, p_until date, p_with_drafts boolean) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.readable_year(p_tenant, p_actor, p_year);
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.code), '[]') from (
    select a.id as account_id, a.code, a.name, sum(l.debit) as debit, sum(l.credit) as credit, sum(l.debit - l.credit) as balance
    from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id join finance.accounts a on a.id = l.account_id
    where e.fiscal_year_id = p_year and (p_until is null or e.entry_date <= p_until) and (p_with_drafts or e.status = 'posted') group by a.id) x);
end $$;

create function finance.account_ledger(p_tenant uuid, p_actor uuid, p_year uuid, p_account uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.readable_year(p_tenant, p_actor, p_year);
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.entry_date, x.number, x.position), '[]') from (
    select l.id, l.position, e.entry_date, e.entry_number as number, j.code as journal, e.piece_ref, coalesce(nullif(l.label, ''), e.description) as label, l.aux_code, l.aux_name,
      l.debit, l.credit, private.letter_code(l.letter) as letter, sum(l.debit - l.credit) over (order by e.entry_date, e.entry_number, l.position) as balance
    from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id join finance.journals j on j.id = e.journal_id
    where e.fiscal_year_id = p_year and e.status = 'posted' and l.account_id = p_account) x);
end $$;

-- Matches posted lines of one account and one third party that balance, or undoes the matching.
create function finance.match_lines(p_tenant uuid, p_actor uuid, p_lines uuid[], p_matched boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_entity uuid; r record;
begin
  select min(e.entity_id::text)::uuid into v_entity from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id where l.tenant_id = p_tenant and l.id = any (p_lines);
  if v_entity is null then raise exception 'Lignes introuvables.' using errcode = 'P0002'; end if;
  perform private.lock_ledger(p_tenant, p_actor, v_entity, 'finance.manage');
  select count(*) as n, count(distinct (e.entity_id, l.account_id, l.aux_code)) as groups, sum(l.debit) - sum(l.credit) as gap, min(a.code) as code,
    bool_and(e.status = 'posted') as posted, bool_or(l.letter is not null) as matched into r
  from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id join finance.accounts a on a.id = l.account_id where l.tenant_id = p_tenant and l.id = any (p_lines);
  if not p_matched then
    -- The whole group is undone.
    update finance.journal_lines l set letter = null, lettered_on = null from finance.journal_entries e where e.id = l.journal_entry_id and e.entity_id = v_entity
      and l.letter in (select letter from finance.journal_lines where id = any (p_lines) and tenant_id = p_tenant);
    return;
  end if;
  if r.n <> cardinality(p_lines) or r.groups <> 1 or left(r.code, 1) <> '4' or not r.posted then
    raise exception 'Choisissez des lignes validées du même compte de tiers.';
  end if;
  if r.matched then raise exception 'Une de ces lignes est déjà lettrée.'; end if;
  if r.gap <> 0 or r.n < 2 then raise exception 'Les lignes choisies ne s''équilibrent pas.'; end if;
  perform private.letter_lines(v_entity, p_lines);
end $$;

-- Locking and closing ---------------------------------------------------------------------------------

create function finance.lock_period(p_tenant uuid, p_actor uuid, p_year uuid, p_until date) returns void
language plpgsql security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year);
begin
  perform private.lock_ledger(p_tenant, p_actor, y.entity_id, 'finance.post');
  select * into y from finance.fiscal_years where id = p_year;
  if y.status <> 'open' then raise exception 'Cet exercice est clos.'; end if;
  if p_until not between y.starts_on and y.ends_on then raise exception 'Cette date est hors de l''exercice.'; end if;
  if p_until <= y.locked_until then raise exception 'La période est déjà verrouillée jusqu''au %.', to_char(y.locked_until, 'DD/MM/YYYY'); end if;
  if exists (select 1 from finance.journal_entries where fiscal_year_id = p_year and status = 'draft' and entry_date <= p_until) then
    raise exception 'Il reste des brouillons à valider dans cette période.';
  end if;
  update finance.fiscal_years set locked_until = p_until where id = p_year;
  perform private.log(p_tenant, p_actor, 'period.locked', 'fiscal_year', p_year, jsonb_build_object('name', y.code, 'until', p_until));
end $$;

-- Carries the balances into the next year, which is created if needed. Cannot be undone.
create function finance.close_year(p_tenant uuid, p_actor uuid, p_year uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year); n finance.fiscal_years; v_id uuid; v_result numeric; v_lines jsonb;
begin
  perform private.lock_ledger(p_tenant, p_actor, y.entity_id, 'finance.post');
  select * into y from finance.fiscal_years where id = p_year;
  if y.status <> 'open' then raise exception 'Cet exercice est clos.'; end if;
  if y.ends_on >= billing.today() then raise exception 'Cet exercice n''est pas terminé.'; end if;
  if exists (select 1 from finance.fiscal_years where entity_id = y.entity_id and status = 'open' and ends_on < y.starts_on) then raise exception 'Clôturez d''abord l''exercice précédent.'; end if;
  if exists (select 1 from finance.journal_entries where fiscal_year_id = p_year and status = 'draft') then raise exception 'Il reste des brouillons à valider.'; end if;
  select * into n from finance.fiscal_years where entity_id = y.entity_id and starts_on = y.ends_on + 1;
  if n.id is null then
    insert into finance.fiscal_years (tenant_id, entity_id, code, starts_on, ends_on)
    values (p_tenant, y.entity_id, 'Exercice ' || to_char(y.ends_on + interval '1 year', 'YYYY-MM'), y.ends_on + 1, (y.ends_on + 1 + interval '1 year' - interval '1 day')::date) returning * into n;
  end if;
  select coalesce(sum(l.credit - l.debit), 0) into v_result from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id
    join finance.accounts a on a.id = l.account_id where e.fiscal_year_id = p_year and left(a.code, 1) in ('6', '7');
  select jsonb_agg(private.line(code, greatest(balance, 0), greatest(-balance, 0), aux_code, aux_name) order by code, aux_code) into v_lines from (
    select code, aux_code, max(aux_name) as aux_name, sum(balance) as balance from (
      select a.code, l.aux_code, l.aux_name, l.debit - l.credit as balance from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id
        join finance.accounts a on a.id = l.account_id where e.fiscal_year_id = p_year and left(a.code, 1) not in ('6', '7')
      union all select case when v_result > 0 then '120000' else '129000' end, '', '', -v_result) t
    group by code, aux_code having sum(balance) <> 0) x;
  if v_lines is not null then
    insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, source_type, source_id, created_by)
    select p_tenant, y.entity_id, id, n.id, n.starts_on, 'AN', n.starts_on, 'À-nouveaux ' || y.code, 'opening', p_year, p_actor from finance.journals where tenant_id = p_tenant and code = 'AN'
    returning id into v_id;
    perform private.write_lines(p_tenant, v_id, v_lines);
    perform private.post(p_tenant, p_actor, n.id, array[v_id]);
  end if;
  update finance.fiscal_years set status = 'closed', closed_at = now(), locked_until = ends_on where id = p_year;
  perform private.log(p_tenant, p_actor, 'fiscal_year.closed', 'fiscal_year', p_year, jsonb_build_object('name', y.code, 'result', v_result));
  return n.id;
end $$;

-- The lines of the French audit file (FEC, article A47 A-1 of the LPF): opening entries first, then by number.
create function finance.fec(p_tenant uuid, p_actor uuid, p_year uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year); v_siren text;
begin
  perform private.require_right(p_tenant, p_actor, 'finance.manage', 'finance', y.entity_id);
  select siren into v_siren from billing.company_profiles where entity_id = y.entity_id;
  if v_siren is null then raise exception 'Renseignez d''abord le SIREN de la société dans les paramètres.'; end if;
  perform private.log(p_tenant, p_actor, 'fec.exported', 'fiscal_year', p_year, jsonb_build_object('name', y.code));
  return jsonb_build_object('siren', v_siren, 'ends_on', y.ends_on, 'lines', (
    select coalesce(jsonb_agg(jsonb_build_array(j.code, j.name, e.entry_number, e.entry_date, a.code, a.name, l.aux_code, l.aux_name, coalesce(nullif(e.piece_ref, ''), e.entry_number::text),
        coalesce(e.piece_date, e.entry_date), coalesce(nullif(l.label, ''), e.description), l.debit::text, l.credit::text, coalesce(private.letter_code(l.letter), ''), l.lettered_on,
        (e.posted_at at time zone 'Europe/Paris')::date) order by j.journal_type <> 'opening', e.entry_number, l.position), '[]')
    from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id join finance.journals j on j.id = e.journal_id join finance.accounts a on a.id = l.account_id
    where e.fiscal_year_id = p_year and e.status = 'posted'));
end $$;

revoke all on all functions in schema finance from public, anon, authenticated;
grant usage on schema finance to service_role;
grant execute on all functions in schema finance to service_role;
do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace = 'private'::regnamespace and proname in (
    'create_ledger_setup', 'create_ledger', 'protect_entry', 'protect_journal_line', 'letter_code', 'lock_ledger', 'open_year', 'write_lines', 'lock_entry', 'post',
    'letter_lines', 'line', 'accounting_events', 'readable_year') loop
    execute format('revoke all on function %s from public', f);
  end loop;
end $$;
