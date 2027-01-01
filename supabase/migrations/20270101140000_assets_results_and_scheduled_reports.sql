-- Fixed assets and their depreciation, what becomes of the result of a closed year, reports sent by e-mail.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

-- 1. Accounts

select pg_temp.patch('private.create_ledger_setup'::regproc, '(''106000'', ''Réserves'', ''equity''),', '(''106000'', ''Réserves'', ''equity''), (''106100'', ''Réserve légale'', ''equity''), (''106800'', ''Autres réserves'', ''equity''),
    (''457000'', ''Associés - Dividendes à payer'', ''liability''), (''218300'', ''Matériel de bureau et matériel informatique'', ''asset''), (''218200'', ''Matériel de transport'', ''asset''), (''218400'', ''Mobilier'', ''asset''),
    (''657000'', ''Valeurs comptables des immobilisations cédées'', ''expense''), (''757000'', ''Produits des cessions d''''immobilisations'', ''income''),');
insert into finance.accounts (tenant_id, code, name, account_type)
  select t.id, a.* from platform.tenants t cross join (values ('106100', 'Réserve légale', 'equity'), ('106800', 'Autres réserves', 'equity'), ('457000', 'Associés - Dividendes à payer', 'liability'),
    ('218300', 'Matériel de bureau et matériel informatique', 'asset'), ('218200', 'Matériel de transport', 'asset'), ('218400', 'Mobilier', 'asset'),
    ('657000', 'Valeurs comptables des immobilisations cédées', 'expense'), ('757000', 'Produits des cessions d''immobilisations', 'income')) a(code, name, kind)
  where exists (select 1 from finance.accounts x where x.tenant_id = t.id) on conflict (tenant_id, code) do nothing;

-- 2. Fixed assets, straight line

create table finance.assets (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  entity_id uuid not null,
  name text not null check (length(name) between 1 and 200),
  account_id uuid not null,
  amount numeric(14, 2) not null check (amount > 0),
  in_service_on date not null,
  years numeric(4, 1) not null check (years between 1 and 50),
  reference text not null default '',
  disposed_on date check (disposed_on >= in_service_on),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (tenant_id, id),
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id),
  foreign key (tenant_id, account_id) references finance.accounts (tenant_id, id)
);
create index on finance.assets (tenant_id, entity_id);
create index on finance.assets (tenant_id, account_id);
create index on finance.assets (created_by);
alter table finance.assets enable row level security;
revoke all on finance.assets from public, anon, authenticated;

-- Which entry was made for which year or asset. A cancelled entry no longer counts: another one can be made.
create table finance.made_entries (
  entry_id uuid primary key references finance.journal_entries(id) on delete cascade,
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  kind text not null check (kind in ('depreciation', 'disposal', 'result')),
  subject_id uuid not null
);
create index on finance.made_entries (kind, subject_id);
create index on finance.made_entries (tenant_id);
alter table finance.made_entries enable row level security;
revoke all on finance.made_entries from public, anon, authenticated;
create function private.made_entry(p_kind text, p_subject uuid) returns finance.journal_entries language sql stable set search_path = '' as $$
  select e.* from finance.made_entries m join finance.journal_entries e on e.id = m.entry_id
    where m.kind = p_kind and m.subject_id = p_subject and not exists (select 1 from finance.journal_entries where source_type = 'reversal' and source_id = e.id)
$$;
create function private.make_entry(p_tenant uuid, p_actor uuid, p_year finance.fiscal_years, p_kind text, p_subject uuid, p_date date, p_ref text, p_description text, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, source_type, created_by)
    select p_tenant, p_year.entity_id, j.id, p_year.id, p_date, p_ref, p_date, p_description, p_kind, p_actor from finance.journals j where j.tenant_id = p_tenant and j.code = 'OD' returning id into v_id;
  insert into finance.made_entries values (v_id, p_tenant, p_kind, p_subject);
  perform private.write_lines(p_tenant, v_id, p_lines);
  return v_id;
end $$;
create function private.asset_booked(a finance.assets) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from finance.fiscal_years f cross join lateral private.made_entry('depreciation', f.id) e where f.entity_id = a.entity_id and a.in_service_on <= f.ends_on and a.created_at <= e.created_at)
$$;

-- Months of 30 days, from the first day in service to the last day counted.
create function private.days_360(p_from date, p_to date) returns integer language sql immutable set search_path = '' as $$
  select case when p_to < p_from then 0 else ((extract(year from p_to) - extract(year from p_from)) * 360 + (extract(month from p_to) - extract(month from p_from)) * 30
    + case when p_to = (date_trunc('month', p_to) + interval '1 month - 1 day')::date then 30 else extract(day from p_to) end - least(extract(day from p_from), 30) + 1)::integer end
$$;
-- Depreciated since the start: a year is the difference between two totals, so that cents never get lost.
create function private.depreciated(a finance.assets, p_on date) returns numeric language sql stable set search_path = '' as $$
  select least(a.amount, round(a.amount * private.days_360(a.in_service_on, least(p_on, coalesce(a.disposed_on, p_on))) / (a.years * 360), 2))
$$;
create function private.depreciation_account(p_tenant uuid, p_account uuid) returns text language plpgsql security definer set search_path = '' as $$
declare a finance.accounts; v_code text;
begin
  select * into a from finance.accounts where tenant_id = p_tenant and id = p_account;
  v_code := '28' || substr(rpad(a.code, 6, '0'), 2, 4);
  insert into finance.accounts (tenant_id, code, name, account_type) values (p_tenant, v_code, 'Amortissements - ' || a.name, 'asset') on conflict (tenant_id, code) do nothing;
  return v_code;
end $$;
create function private.asset_json(a finance.assets, y finance.fiscal_years) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', a.id, 'name', a.name, 'account', c.code, 'account_name', c.name, 'amount', a.amount, 'in_service_on', a.in_service_on, 'years', a.years, 'reference', a.reference, 'disposed_on', a.disposed_on,
    'before', private.depreciated(a, y.starts_on - 1), 'charge', private.depreciated(a, y.ends_on) - private.depreciated(a, y.starts_on - 1), 'after', private.depreciated(a, y.ends_on),
    'net', case when a.disposed_on <= y.ends_on then 0 else a.amount - private.depreciated(a, y.ends_on) end,
    -- Its figures are in an entry: they can no longer change.
    'is_booked', private.asset_booked(a))
  from finance.accounts c where c.id = a.account_id
$$;
create function finance.list_assets(p_tenant uuid, p_actor uuid, p_year uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year);
begin
  return jsonb_build_object('entry', (select jsonb_build_object('id', id, 'status', status) from private.made_entry('depreciation', y.id) where id is not null),
    'items', (select coalesce(jsonb_agg(private.asset_json(a, y) order by c.code, a.in_service_on, a.name), '[]') from finance.assets a join finance.accounts c on c.id = a.account_id
      where a.tenant_id = p_tenant and a.entity_id = y.entity_id and a.in_service_on <= y.ends_on and coalesce(a.disposed_on >= y.starts_on, true)));
end $$;
-- Year by year, on the accounting years of 12 months that end like this one.
create function finance.asset_plan(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare a finance.assets; v_end date; v_start date; v jsonb := '[]'; v_before numeric := 0; v_after numeric;
begin
  select * into a from finance.assets where tenant_id = p_tenant and id = p_id;
  if a.id is null or not private.has_permission(p_tenant, p_actor, 'finance.read', a.entity_id) then raise exception 'Immobilisation introuvable.' using errcode = 'P0002'; end if;
  select ends_on into v_end from finance.fiscal_years where entity_id = a.entity_id order by ends_on desc limit 1;
  v_end := coalesce(v_end, (extract(year from a.in_service_on) || '-12-31')::date);
  -- The first end of year after the first day in service.
  v_end := (date_trunc('month', v_end) + make_interval(years => (extract(year from a.in_service_on) - extract(year from v_end))::integer) + interval '1 month - 1 day')::date;
  if v_end < a.in_service_on then v_end := (date_trunc('month', v_end) + interval '13 months - 1 day')::date; end if;
  for i in 1..60 loop
    v_start := greatest(a.in_service_on, (date_trunc('month', v_end) - interval '11 months')::date);
    v_after := private.depreciated(a, v_end);
    v := v || jsonb_build_object('starts_on', v_start, 'ends_on', least(v_end, coalesce(a.disposed_on, v_end)), 'charge', v_after - v_before, 'after', v_after, 'net', a.amount - v_after);
    exit when v_after >= a.amount or a.disposed_on <= v_end;
    v_before := v_after; v_end := (date_trunc('month', v_end) + interval '13 months - 1 day')::date;
  end loop;
  return v;
end $$;
create function finance.save_asset(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_name text, p_account text, p_amount numeric, p_in_service_on date, p_years numeric, p_reference text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare a finance.assets; v_account uuid; v_id uuid := p_id;
begin
  perform private.lock_ledger(p_tenant, p_actor, p_entity, 'finance.manage');
  select id into v_account from finance.accounts where tenant_id = p_tenant and code = p_account and is_active and code ~ '^2[01]';
  if v_account is null then raise exception 'Choisissez un compte d''immobilisation (20 ou 21).'; end if;
  if p_account ~ '^211' then raise exception 'Un terrain ne s''amortit pas.'; end if;
  if p_id is null then
    insert into finance.assets (tenant_id, entity_id, name, account_id, amount, in_service_on, years, reference, created_by)
      values (p_tenant, p_entity, p_name, v_account, p_amount, p_in_service_on, p_years, p_reference, p_actor) returning id into v_id;
  else
    select * into a from finance.assets where tenant_id = p_tenant and id = p_id and entity_id = p_entity for update;
    if a.id is null then raise exception 'Immobilisation introuvable.' using errcode = 'P0002'; end if;
    if a.disposed_on is not null then raise exception 'Cette immobilisation est sortie.'; end if;
    if (a.account_id, a.amount, a.in_service_on, a.years) is distinct from (v_account, p_amount, p_in_service_on, p_years) and private.asset_booked(a) then
      raise exception 'Un amortissement est déjà passé : seuls le nom et la référence peuvent changer.';
    end if;
    update finance.assets set name = p_name, account_id = v_account, amount = p_amount, in_service_on = p_in_service_on, years = p_years, reference = p_reference where id = p_id;
  end if;
  perform private.log(p_tenant, p_actor, 'asset.saved', 'asset', v_id, jsonb_build_object('name', p_name, 'amount', p_amount));
  return v_id;
end $$;
create function finance.delete_asset(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a finance.assets;
begin
  select * into a from finance.assets where tenant_id = p_tenant and id = p_id;
  if a.id is null then raise exception 'Immobilisation introuvable.' using errcode = 'P0002'; end if;
  perform private.lock_ledger(p_tenant, p_actor, a.entity_id, 'finance.manage');
  if a.disposed_on is not null or private.asset_booked(a) then raise exception 'Cette immobilisation est dans une écriture : enregistrez plutôt sa sortie.'; end if;
  delete from finance.assets where id = p_id;
  perform private.log(p_tenant, p_actor, 'asset.deleted', 'asset', p_id, jsonb_build_object('name', a.name));
end $$;

-- One draft for the whole year, on its last day. Deleting the draft allows a new one.
create function finance.book_depreciation(p_tenant uuid, p_actor uuid, p_year uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year); v_lines jsonb; v_id uuid; v_total numeric;
begin
  perform private.lock_ledger(p_tenant, p_actor, y.entity_id, 'finance.manage');
  if (private.open_year(y.entity_id, y.ends_on)).id is null then raise exception 'Cet exercice est clos ou verrouillé.'; end if;
  if (private.made_entry('depreciation', p_year)).id is not null then raise exception 'L''écriture de cet exercice existe déjà. Supprimez ou annulez-la pour la refaire.'; end if;
  -- What left during the year was depreciated by the entry of its exit.
  select jsonb_agg(private.line(private.depreciation_account(p_tenant, account_id), 0, charge) order by account_id), sum(charge) into v_lines, v_total from (
    select a.account_id, sum(private.depreciated(a, y.ends_on) - private.depreciated(a, y.starts_on - 1)) as charge from finance.assets a
    where a.tenant_id = p_tenant and a.entity_id = y.entity_id and (a.disposed_on is null or a.disposed_on > y.ends_on) group by a.account_id) x where charge > 0;
  if v_lines is null then raise exception 'Aucun amortissement à passer pour cet exercice.'; end if;
  v_id := private.make_entry(p_tenant, p_actor, y, 'depreciation', p_year, y.ends_on, 'AMORT', 'Amortissements ' || y.code, jsonb_build_array(private.line('681000', v_total, 0)) || v_lines);
  return v_id;
end $$;

-- Sold or thrown away: the charge of the year until that day, then the asset and its depreciation leave the books. The sale itself is an invoice.
create function finance.dispose_asset(p_tenant uuid, p_actor uuid, p_id uuid, p_disposed_on date) returns uuid
language plpgsql security definer set search_path = '' as $$
declare a finance.assets; y finance.fiscal_years; v_id uuid; v_account text; v_dep text; v_charge numeric; v_total numeric;
begin
  select * into a from finance.assets where tenant_id = p_tenant and id = p_id;
  if a.id is null then raise exception 'Immobilisation introuvable.' using errcode = 'P0002'; end if;
  perform private.lock_ledger(p_tenant, p_actor, a.entity_id, 'finance.manage');
  select * into a from finance.assets where id = p_id for update;
  if a.disposed_on is not null then raise exception 'Cette immobilisation est déjà sortie.'; end if;
  if p_disposed_on < a.in_service_on or p_disposed_on > billing.today() then raise exception 'La date de sortie est incorrecte.'; end if;
  y := private.open_year(a.entity_id, p_disposed_on);
  if y.id is null then raise exception 'Cette date n''est pas dans une période ouverte.'; end if;
  if (private.made_entry('depreciation', y.id)).id is not null then raise exception 'Les amortissements de cet exercice sont déjà passés. Supprimez ou annulez leur écriture d''abord.'; end if;
  update finance.assets set disposed_on = p_disposed_on where id = p_id returning * into a;
  select code into v_account from finance.accounts where id = a.account_id;
  v_dep := private.depreciation_account(p_tenant, a.account_id);
  v_total := private.depreciated(a, p_disposed_on); v_charge := v_total - private.depreciated(a, y.starts_on - 1);
  v_id := private.make_entry(p_tenant, p_actor, y, 'disposal', a.id, p_disposed_on, 'SORTIE', 'Sortie : ' || a.name, jsonb_build_array(private.line('681000', v_charge, 0), private.line(v_dep, 0, v_charge),
    private.line(v_dep, v_total, 0), private.line('657000', a.amount - v_total, 0), private.line(v_account, 0, a.amount)));
  perform private.log(p_tenant, p_actor, 'asset.disposed', 'asset', p_id, jsonb_build_object('name', a.name));
  return v_id;
end $$;
-- Deleting the draft of an exit, or cancelling it, brings the asset back. Deleting the draft that cancels it removes the asset again.
create function private.on_disposal_undone() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.kind = 'disposal' and not exists (select 1 from finance.journal_entries where source_type = 'reversal' and source_id = old.entry_id) then update finance.assets set disposed_on = null where id = old.subject_id; end if;
  return null;
end $$;
create trigger restore_asset after delete on finance.made_entries for each row execute function private.on_disposal_undone();
create function private.on_disposal_reversed() returns trigger language plpgsql security definer set search_path = '' as $$
declare a uuid; d date;
begin
  if tg_op = 'INSERT' then
    update finance.assets set disposed_on = null where id = (select subject_id from finance.made_entries where kind = 'disposal' and entry_id = new.source_id);
  else
    select m.subject_id, e.entry_date into a, d from finance.made_entries m join finance.journal_entries e on e.id = m.entry_id where m.kind = 'disposal' and m.entry_id = old.source_id;
    if exists (select 1 from finance.assets where id = a and disposed_on is not null) then raise exception 'Cette immobilisation est sortie une seconde fois : supprimez d''abord cette sortie.'; end if;
    update finance.assets set disposed_on = d where id = a;
  end if;
  return null;
end $$;
create trigger disposal_reversed after insert on finance.journal_entries for each row when (new.source_type = 'reversal') execute function private.on_disposal_reversed();
create trigger disposal_kept after delete on finance.journal_entries for each row when (old.source_type = 'reversal') execute function private.on_disposal_reversed();

-- 3. The result of a closed year

create function finance.result_to_allocate(p_tenant uuid, p_actor uuid, p_year uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year); n finance.fiscal_years; b record; v_floor numeric;
begin
  if y.status <> 'closed' then raise exception 'Clôturez d''abord cet exercice.'; end if;
  select * into n from finance.fiscal_years where entity_id = y.entity_id and starts_on = y.ends_on + 1;
  -- As the next year opened.
  select coalesce(sum(l.credit - l.debit) filter (where a.code like '12%'), 0) as result, coalesce(sum(l.credit - l.debit) filter (where a.code like '11%'), 0) as carried,
    coalesce(sum(l.credit - l.debit) filter (where a.code like '1061%'), 0) as legal, coalesce(sum(l.credit - l.debit) filter (where a.code like '101%'), 0) as capital into b
    from finance.journal_entries e join finance.journal_lines l on l.journal_entry_id = e.id join finance.accounts a on a.id = l.account_id where e.source_type = 'opening' and e.source_id = y.id;
  -- A twentieth of the profit, once former losses are covered, until the reserve reaches a tenth of the capital (L232-10 of the commercial code).
  v_floor := greatest(0, least(round((b.result + least(b.carried, 0)) * 0.05, 2), round(b.capital * 0.1, 2) - b.legal));
  return jsonb_build_object('result', b.result, 'carried', b.carried, 'legal_reserve', b.legal, 'capital', b.capital, 'legal_minimum', case when b.result > 0 then v_floor else 0 end,
    'available', greatest(0, b.result + b.carried), 'next_year', n.code, 'next_starts_on', n.starts_on, 'next_ends_on', n.ends_on,
    'entry', (select jsonb_build_object('id', id, 'status', status, 'entry_date', entry_date) from private.made_entry('result', y.id) where id is not null));
end $$;
create function finance.allocate_result(p_tenant uuid, p_actor uuid, p_year uuid, p_date date, p_legal_reserve numeric, p_other_reserves numeric, p_dividends numeric) returns uuid
language plpgsql security definer set search_path = '' as $$
declare y finance.fiscal_years := private.readable_year(p_tenant, p_actor, p_year); n finance.fiscal_years; r jsonb; v_result numeric; v_carried numeric; v_rest numeric; v_lines jsonb; v_id uuid;
begin
  perform private.lock_ledger(p_tenant, p_actor, y.entity_id, 'finance.manage');
  r := finance.result_to_allocate(p_tenant, p_actor, p_year);
  if r -> 'entry' <> 'null' then raise exception 'L''affectation est déjà passée. Supprimez ou annulez son écriture pour la refaire.'; end if;
  v_result := (r ->> 'result')::numeric; v_carried := (r ->> 'carried')::numeric;
  if v_result = 0 then raise exception 'Il n''y a pas de résultat à affecter.'; end if;
  n := private.open_year(y.entity_id, p_date);
  if n.id is null or p_date <= y.ends_on then raise exception 'Cette date n''est pas dans une période ouverte après l''exercice.'; end if;
  if p_legal_reserve + p_other_reserves + p_dividends > (r ->> 'available')::numeric then raise exception 'Vous répartissez plus que le bénéfice disponible : %.', private.euros((r ->> 'available')::numeric); end if;
  -- What is neither kept nor paid stays carried forward, on the side of its sign.
  v_rest := v_result + v_carried - p_legal_reserve - p_other_reserves - p_dividends;
  v_lines := jsonb_build_array(private.line('120000', greatest(v_result, 0), 0), private.line('129000', 0, greatest(-v_result, 0)), private.line('106100', 0, p_legal_reserve), private.line('106800', 0, p_other_reserves), private.line('457000', 0, p_dividends),
    private.line('110000', greatest(greatest(v_carried, 0) - greatest(v_rest, 0), 0), greatest(greatest(v_rest, 0) - greatest(v_carried, 0), 0)),
    private.line('119000', greatest(greatest(-v_rest, 0) - greatest(-v_carried, 0), 0), greatest(greatest(-v_carried, 0) - greatest(-v_rest, 0), 0)));
  v_id := private.make_entry(p_tenant, p_actor, n, 'result', p_year, p_date, 'AG', 'Affectation du résultat ' || y.code, v_lines);
  return v_id;
end $$;

-- 4. Reports by e-mail. Each person gets what their own rights allow, on the day it leaves.

create table reports.schedules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  report_id uuid not null references reports.saved(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  frequency text not null check (frequency in ('daily', 'weekly', 'monthly')),
  next_on date not null,
  last_sent_at timestamptz,
  last_error text not null default '',
  attempts smallint not null default 0,
  next_at timestamptz not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (report_id, user_id)
);
create index on reports.schedules (tenant_id);
create index on reports.schedules (user_id);
create index on reports.schedules (created_by);
create index on reports.schedules (next_at);
alter table reports.schedules enable row level security;
revoke all on reports.schedules from public, anon, authenticated;

-- Daily; on Mondays; on the first of the month.
create function private.next_sending(p_frequency text, p_after date) returns date language sql immutable set search_path = '' as $$
  select case p_frequency when 'daily' then p_after + 1 when 'weekly' then (date_trunc('week', p_after) + interval '7 days')::date else (date_trunc('month', p_after) + interval '1 month')::date end
$$;
create function private.sending_time(p_day date) returns timestamptz language sql stable set search_path = '' as $$ select (p_day + time '06:00') at time zone 'Europe/Paris' $$;
create function private.readable_report(p_tenant uuid, p_actor uuid, p_id uuid) returns reports.saved language plpgsql stable set search_path = '' as $$
declare r reports.saved;
begin
  select s.* into r from reports.saved s join reports.sources c on c.code = s.definition ->> 'source' where s.tenant_id = p_tenant and s.id = p_id and (s.shared or s.created_by = p_actor) and private.has_permission_somewhere(p_tenant, p_actor, c.permission);
  if r.id is null then raise exception 'Rapport introuvable.' using errcode = 'P0002'; end if;
  return r;
end $$;
create function reports.get_schedule(p_tenant uuid, p_actor uuid, p_report uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r reports.saved;
begin
  perform private.require_member(p_tenant, p_actor);
  r := private.readable_report(p_tenant, p_actor, p_report);
  return jsonb_build_object('mail_ready', private.setting_on(null, 'mail.enabled'), 'can_choose', r.created_by = p_actor and r.shared,
    'mine', (select jsonb_build_object('frequency', frequency, 'next_on', next_on, 'last_sent_at', last_sent_at, 'last_error', last_error) from reports.schedules where report_id = r.id and user_id = p_actor),
    'people', case when r.created_by = p_actor and r.shared then (select coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'email', private.email_of(m.user_id), 'frequency', s.frequency) order by private.email_of(m.user_id)), '[]')
      from iam.tenant_memberships m left join reports.schedules s on s.report_id = r.id and s.user_id = m.user_id join reports.sources c on c.code = r.definition ->> 'source'
      where m.tenant_id = p_tenant and m.status = 'active' and m.user_id <> p_actor and not private.is_api_key(m.user_id) and private.has_permission_somewhere(p_tenant, m.user_id, c.permission)) else '[]' end);
end $$;
-- For oneself; or, by the author of a shared report, for a colleague who may read this data. Anyone can stop what they receive.
create function reports.set_schedule(p_tenant uuid, p_actor uuid, p_report uuid, p_user uuid, p_frequency text) returns void
language plpgsql security definer set search_path = '' as $$
declare r reports.saved; v_user uuid := coalesce(p_user, p_actor);
begin
  perform private.require_member(p_tenant, p_actor);
  r := private.readable_report(p_tenant, p_actor, p_report);
  if v_user <> p_actor then
    if r.created_by <> p_actor then raise exception 'not_authorized' using errcode = '42501'; end if;
    if p_frequency is not null and (not private.is_active_member(p_tenant, v_user) or private.is_api_key(v_user)) then raise exception 'Personne introuvable.' using errcode = 'P0002'; end if;
    if p_frequency is not null then perform private.readable_report(p_tenant, v_user, p_report); end if;
  end if;
  if p_frequency is null then
    delete from reports.schedules where report_id = p_report and user_id = v_user;
  else
    insert into reports.schedules (tenant_id, report_id, user_id, frequency, next_on, next_at, created_by)
      select p_tenant, p_report, v_user, p_frequency, d, private.sending_time(d), p_actor from private.next_sending(p_frequency, billing.today()) d
      on conflict (report_id, user_id) do update set frequency = excluded.frequency, next_on = excluded.next_on, attempts = 0, next_at = excluded.next_at, last_error = '';
  end if;
  if v_user <> p_actor then perform private.log(p_tenant, p_actor, 'report.scheduled', 'report', p_report, jsonb_build_object('name', r.name, 'to', private.email_of(v_user))); end if;
end $$;

-- Taken for 15 minutes. A person who left, or a company that closed, receives nothing.
create function reports.claim_sending() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s reports.schedules; r reports.saved;
begin
  select x.* into s from reports.schedules x where x.next_at <= now() order by x.next_at, x.created_at limit 1 for update skip locked;
  if s.id is null then return null; end if;
  if not private.is_active_member(s.tenant_id, s.user_id) then
    delete from reports.schedules where id = s.id;
    return reports.claim_sending();
  end if;
  update reports.schedules set attempts = attempts + 1, next_at = now() + interval '15 minutes' where id = s.id;
  select * into r from reports.saved where id = s.report_id;
  return jsonb_build_object('id', s.id, 'tenant_id', s.tenant_id, 'company', (select legal_name from platform.tenants where id = s.tenant_id), 'user_id', s.user_id, 'email', private.email_of(s.user_id),
    'name', r.name, 'definition', r.definition, 'allowed', r.shared or r.created_by = s.user_id, 'frequency', s.frequency);
end $$;
-- After three failures, or when the person may no longer read the report, the next date is awaited.
create function reports.finish_sending(p_id uuid, p_error text) returns void
language sql security definer set search_path = '' as $$
  update reports.schedules set last_error = coalesce(p_error, ''), last_sent_at = case when p_error is null then now() else last_sent_at end,
    next_on = case when p_error is null or attempts >= 3 then private.next_sending(frequency, billing.today()) else next_on end,
    attempts = case when p_error is null or attempts >= 3 then 0 else attempts end, next_at = case when p_error is null or attempts >= 3 then private.sending_time(private.next_sending(frequency, billing.today())) else next_at end where id = p_id
$$;

revoke all on function private.days_360(date, date), private.depreciated(finance.assets, date), private.depreciation_account(uuid, uuid), private.asset_json(finance.assets, finance.fiscal_years), private.asset_booked(finance.assets),
  finance.list_assets(uuid, uuid, uuid), finance.asset_plan(uuid, uuid, uuid), finance.save_asset(uuid, uuid, uuid, uuid, text, text, numeric, date, numeric, text), finance.delete_asset(uuid, uuid, uuid),
  finance.book_depreciation(uuid, uuid, uuid), finance.dispose_asset(uuid, uuid, uuid, date), private.on_disposal_undone(), private.on_disposal_reversed(), private.made_entry(text, uuid), private.make_entry(uuid, uuid, finance.fiscal_years, text, uuid, date, text, text, jsonb), finance.result_to_allocate(uuid, uuid, uuid), finance.allocate_result(uuid, uuid, uuid, date, numeric, numeric, numeric),
  private.next_sending(text, date), private.sending_time(date), private.readable_report(uuid, uuid, uuid), reports.get_schedule(uuid, uuid, uuid), reports.set_schedule(uuid, uuid, uuid, uuid, text), reports.claim_sending(), reports.finish_sending(uuid, text) from public, anon, authenticated;
grant execute on function finance.list_assets(uuid, uuid, uuid), finance.asset_plan(uuid, uuid, uuid), finance.save_asset(uuid, uuid, uuid, uuid, text, text, numeric, date, numeric, text), finance.delete_asset(uuid, uuid, uuid),
  finance.book_depreciation(uuid, uuid, uuid), finance.dispose_asset(uuid, uuid, uuid, date), finance.result_to_allocate(uuid, uuid, uuid), finance.allocate_result(uuid, uuid, uuid, date, numeric, numeric, numeric),
  reports.get_schedule(uuid, uuid, uuid), reports.set_schedule(uuid, uuid, uuid, uuid, text), reports.claim_sending(), reports.finish_sending(uuid, text) to service_role;
