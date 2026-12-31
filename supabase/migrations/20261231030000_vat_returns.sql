-- VAT due when the customer pays (services), and the monthly or quarterly VAT return (form 3310-CA3).

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

create table finance.vat_returns (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  entity_id uuid not null,
  starts_on date not null,
  ends_on date not null check (ends_on >= starts_on),
  amounts jsonb not null,  -- the boxes of the form, in whole euros
  entry_id uuid references finance.journal_entries(id),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  cancelled_at timestamptz,
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id)
);
create index on finance.vat_returns (tenant_id, entity_id, ends_on);
alter table finance.vat_returns enable row level security;
revoke all on finance.vat_returns from public, anon, authenticated;

-- tax_code: a rate on VAT collected, or why a sale has none (the codes of EN 16931).
alter table finance.journal_lines
  add column tax_code text check (tax_code in ('20', '10', '5.5', '2.1', 'E', 'AE', 'K', 'G')),
  add column tax_base numeric(16,2), add column vat_return_id uuid references finance.vat_returns(id);
create index on finance.journal_lines (vat_return_id) where vat_return_id is not null;
select pg_temp.patch('private.protect_journal_line'::regproc, '{letter,lettered_on}', '{letter,lettered_on,vat_return_id}');

select pg_temp.patch('private.create_ledger_setup'::regproc, '(''445510'', ''TVA à décaisser'', ''liability''),', '(''445200'', ''TVA due intracommunautaire'', ''liability''),
    (''445280'', ''TVA due sur les services achetés à l''''étranger'', ''liability''), (''445510'', ''TVA à décaisser'', ''liability''),
    (''445800'', ''TVA à régulariser ou en attente'', ''liability''), (''445830'', ''Remboursement de TVA demandé'', ''asset''),');
select private.create_ledger_setup(id) from platform.tenants;

-- Suppliers of services: their VAT can be deducted only once they are paid, unless they opted for debits.
alter table procurement.suppliers add column vat_on_payment boolean not null default false;
alter table procurement.supplier_invoices add column vat_on_payment boolean not null default false;
select pg_temp.patch('procurement.list_suppliers'::regproc, '''iban'', iban,', '''iban'', iban, ''vat_on_payment'', vat_on_payment,');
select pg_temp.patch('procurement.save_supplier'::regproc, 'iban = r.iban,', 'iban = r.iban, vat_on_payment = coalesce(r.vat_on_payment, vat_on_payment),');
create function private.copy_vat_rule() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  select vat_on_payment into new.vat_on_payment from procurement.suppliers where id = new.supplier_id;
  return new;
end $$;
create trigger copy_vat_rule before insert or update of supplier_id on procurement.supplier_invoices for each row execute function private.copy_vat_rule();

-- Entries -------------------------------------------------------------------------------------------

create or replace function private.write_lines(p_tenant uuid, p_entry uuid, p_lines jsonb) returns void language plpgsql set search_path = '' as $$
declare v_missing text; v_debit numeric; v_credit numeric;
begin
  select string_agg(distinct x ->> 'account', ', ') into v_missing from jsonb_array_elements(p_lines) x
    where not exists (select 1 from finance.accounts where tenant_id = p_tenant and code = x ->> 'account');
  if v_missing is not null then raise exception 'Compte inconnu : %.', v_missing; end if;
  select string_agg(distinct x ->> 'account', ', ') into v_missing from jsonb_array_elements(p_lines) x
    where x ->> 'tax_code' <> '' and case when x ->> 'tax_code' ~ '^[0-9]' then x ->> 'account' !~ '^445(2|71)' else x ->> 'account' !~ '^70' end;
  if v_missing is not null then raise exception 'Ce choix de TVA ne convient pas au compte %.', v_missing; end if;
  insert into finance.journal_lines (tenant_id, journal_entry_id, position, account_id, debit, credit, label, aux_code, aux_name, match_ref, tax_code, tax_base)
  select p_tenant, p_entry, n, a.id, l.debit, l.credit, coalesce(x ->> 'label', ''), coalesce(x ->> 'aux_code', ''), coalesce(x ->> 'aux_name', ''), (x ->> 'ref')::uuid, l.tax,
    case when l.tax is not null then coalesce((x ->> 'tax_base')::numeric, case when l.tax ~ '^[0-9]' then round((l.debit + l.credit) * 100 / l.tax::numeric, 2) else l.debit + l.credit end) end
  from jsonb_array_elements(p_lines) with ordinality t(x, n) join finance.accounts a on a.tenant_id = p_tenant and a.code = x ->> 'account'
    cross join lateral (select coalesce((x ->> 'debit')::numeric, 0) as debit, coalesce((x ->> 'credit')::numeric, 0) as credit, nullif(x ->> 'tax_code', '') as tax) l
  where l.debit + l.credit > 0;
  select sum(debit), sum(credit) into v_debit, v_credit from finance.journal_lines where journal_entry_id = p_entry;
  if v_debit is null then raise exception 'Une écriture comporte au moins deux lignes.'; end if;
  if v_debit <> v_credit then raise exception 'L''écriture n''est pas équilibrée : débit %, crédit %.', v_debit, v_credit; end if;
end $$;

-- An unchanged line keeps its exact base when a draft is edited.
select pg_temp.patch('finance.save_entry'::regproc, 'and l.aux_code = x ->> ''aux_code'' limit 1)) order by n)',
  'and l.aux_code = x ->> ''aux_code'' limit 1), ''tax_base'', (select l.tax_base from finance.journal_lines l join finance.accounts a on a.id = l.account_id
      where l.journal_entry_id = p_id and a.code = x ->> ''account'' and l.tax_code = x ->> ''tax_code'' and l.debit = (x ->> ''debit'')::numeric and l.credit = (x ->> ''credit'')::numeric limit 1)) order by n)');
select pg_temp.patch('finance.list_entries'::regproc, '''aux_name'', l.aux_name,', '''aux_name'', l.aux_name, ''tax_code'', l.tax_code,');
select pg_temp.patch('finance.reverse_entry'::regproc, 'credit, label, aux_code, aux_name)', 'credit, label, aux_code, aux_name, tax_code, tax_base)',
  'debit, label, aux_code, aux_name from', 'debit, label, aux_code, aux_name, tax_code, tax_base from',
  'if exists (select 1 from finance.journal_entries where source_type = ''reversal''',
  'if e.source_type = ''vat_return'' then raise exception ''Annulez plutôt la déclaration de TVA.''; end if;
  if exists (select 1 from finance.journal_entries where source_type = ''reversal''');

create function private.tax_line(p_account text, p_debit numeric, p_credit numeric, p_tax text, p_base numeric) returns jsonb language sql immutable set search_path = '' as $$
  select private.line(p_account, p_debit, p_credit) || jsonb_build_object('tax_code', p_tax, 'tax_base', p_base)
$$;

-- When a document was issued, to the second: its date is not enough to order events.
alter table billing.documents add column issued_at timestamptz;
create function private.stamp_issue() returns trigger language plpgsql set search_path = '' as $$
begin new.issued_at := clock_timestamp(); return new; end $$;
create trigger stamp_issue before update on billing.documents for each row when (old.status = 'draft' and new.status = 'issued') execute function private.stamp_issue();

-- VAT of a document for each rate, split between services and goods.
create function private.document_vat(p_document uuid) returns table (rate numeric, service_ht numeric, service_vat numeric, goods_ht numeric, goods_vat numeric)
language sql stable set search_path = '' as $$
  select t.rate, t.service, t.vat - t.goods_vat, t.goods, t.goods_vat from (
    select l.vat_rate as rate, coalesce(sum(l.total_ht) filter (where l.item_kind = 'service'), 0) as service, coalesce(sum(l.total_ht) filter (where l.item_kind = 'goods'), 0) as goods,
      round(sum(l.total_ht) * l.vat_rate / 100, 2) as vat,
      case when bool_or(l.item_kind = 'service') then round(coalesce(sum(l.total_ht) filter (where l.item_kind = 'goods'), 0) * l.vat_rate / 100, 2) else round(sum(l.total_ht) * l.vat_rate / 100, 2) end as goods_vat
    from billing.document_lines l where l.document_id = p_document and l.vat_rate > 0 group by l.vat_rate) t
$$;

-- VAT on services that each payment, cancelled payment or credit note makes due, in the order they were recorded.
-- Each step compares what is due after it with what was due before, so roundings never add up.
create function private.vat_moves(p_invoice uuid) returns table (event_id uuid, event text, rate numeric, base numeric, vat numeric)
language sql stable set search_path = '' as $$
  with invoice as (
    select d.id, d.total_ttc from billing.documents d where d.id = p_invoice and not coalesce((d.seller ->> 'vat_on_debits')::boolean, false)
  ), events as (
    select p.id, 'payment' as event, p.created_at as at, p.amount as paid, 0::numeric as credited from billing.payments p join invoice i on i.id = p.invoice_id
      where p.voided_at is null or exists (select 1 from finance.journal_entries e where e.source_type = 'payment' and e.source_id = p.id)
    union all select p.id, 'payment_voided', p.voided_at, -p.amount, 0 from billing.payments p join invoice i on i.id = p.invoice_id
      where p.voided_at is not null and exists (select 1 from finance.journal_entries e where e.source_type = 'payment' and e.source_id = p.id)
    union all select c.id, 'credit_note', c.issued_at, 0, c.total_ttc from billing.documents c join invoice i on i.id = c.source_id where c.kind = 'credit_note' and c.status = 'issued'
  ), states as (
    select e.id, e.event, e.at, r.rate, i.total_ttc - sum(e.credited) over w as total, sum(e.paid) over w as paid,
      r.service_ht - sum(coalesce(c.service_ht, 0)) over w as ht, r.service_vat - sum(coalesce(c.service_vat, 0)) over w as vat
    from invoice i cross join events e cross join lateral private.document_vat(i.id) r
      left join lateral (select * from private.document_vat(e.id) x where e.event = 'credit_note' and x.rate = r.rate) c on true
    where r.service_ht > 0 window w as (partition by r.rate order by e.at, e.event, e.id)
  ), due as (
    select s.*, case when s.total > 0 and s.paid > 0 then round(s.ht * least(s.paid / s.total, 1), 2) else 0 end as due_ht,
      case when s.total > 0 and s.paid > 0 then round(s.vat * least(s.paid / s.total, 1), 2) else 0 end as due_vat from states s)
  select id, event, rate, due_ht - coalesce(lag(due_ht) over o, 0), due_vat - coalesce(lag(due_vat) over o, 0) from due window o as (partition by rate order by at, event, id)
$$;

create function private.vat_move_lines(p_invoice uuid, p_event text, p_id uuid) returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(l), '[]') from private.vat_moves(p_invoice) m
    cross join lateral (values (private.line('445800', greatest(m.vat, 0), greatest(-m.vat, 0), '', '', p_invoice)),
      (private.tax_line('445710', greatest(-m.vat, 0), greatest(m.vat, 0), m.rate::float8::text, abs(m.base)))) v(l)
  where m.event = p_event and m.event_id = p_id and m.vat <> 0
$$;

-- Revenue and VAT of an invoice; the same on the other side for a credit note.
create function private.sale_lines(p_document uuid, p_ref uuid) returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(case when d.kind = 'invoice' then l else l || jsonb_build_object('debit', l -> 'credit', 'credit', l -> 'debit') end order by n), '[]')
  from billing.documents d cross join lateral (
    select 1 as n, private.line(case item_kind when 'goods' then '707000' else '706000' end, 0, sum(total_ht)) as l from billing.document_lines where document_id = d.id and vat_rate > 0 group by item_kind
    union all select 2, private.tax_line(case item_kind when 'goods' then '707000' else '706000' end, 0, sum(total_ht), d.vat_category, sum(total_ht))
      from billing.document_lines where document_id = d.id and vat_rate = 0 group by item_kind
    union all select 3, private.tax_line('445710', 0, goods_vat, rate::float8::text, goods_ht) from private.document_vat(d.id) where goods_ht > 0
    union all select 4, case when (d.seller ->> 'vat_on_debits')::boolean then private.tax_line('445710', 0, service_vat, rate::float8::text, service_ht)
      else private.line('445800', 0, service_vat, '', '', p_ref) end from private.document_vat(d.id) where service_ht > 0) x
  where d.id = p_document
$$;

select pg_temp.patch('private.accounting_events'::regproc,
  $p$private.line('411000', total_ttc, 0, aux, who, id),
      private.line('706000', 0, (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'service')),
      private.line('707000', 0, (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'goods')),
      private.line('445710', 0, total_vat)) from$p$,
  $p$private.line('411000', total_ttc, 0, aux, who, id)) || private.sale_lines(id, id) from$p$,
  $p$jsonb_build_array(
      private.line('706000', (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'service'), 0),
      private.line('707000', (select coalesce(sum(total_ht), 0) from billing.document_lines where document_id = sale.id and item_kind = 'goods'), 0),
      private.line('445710', total_vat, 0), private.line('411000', 0, total_ttc, aux, who, ref)) from$p$,
  $p$private.sale_lines(id, ref) || private.line('411000', 0, total_ttc, aux, who, ref) || private.vat_move_lines(ref, 'credit_note', id) from$p$,
  $p$private.line('411000', 0, amount, aux, who, invoice_id)) from paid$p$, $p$private.line('411000', 0, amount, aux, who, invoice_id)) || private.vat_move_lines(invoice_id, 'payment', id) from paid$p$,
  $p$private.line(bank, 0, amount)) from paid$p$, $p$private.line(bank, 0, amount)) || private.vat_move_lines(invoice_id, 'payment_voided', id) from paid$p$,
  $p$private.line('445660', total - total_ht, 0), private.line('401000', 0, total, aux, who, id)) from$p$,
  $p$case when vat_on_payment then private.line('445800', total - total_ht, 0, '', '', id) else private.line('445660', total - total_ht, 0) end, private.line('401000', 0, total, aux, who, id)) from$p$,
  $p$private.line('401000', total, 0, aux, who, id), private.line('512000', 0, total)) from$p$,
  $p$private.line('401000', total, 0, aux, who, id), private.line('512000', 0, total)) || case when vat_on_payment and total > total_ht
      then jsonb_build_array(private.line('445660', total - total_ht, 0), private.line('445800', 0, total - total_ht, '', '', id)) else '[]' end from$p$);

-- The return ------------------------------------------------------------------------------------------

-- Posted lines about VAT that no return holds yet, up to a date. A line posted late goes into the next return.
-- What is older than the first return made here (p_first when there is none) was declared elsewhere.
create function private.undeclared_vat(p_entity uuid, p_first date, p_until date) returns table (line_id uuid, code text, name text, tax text, base numeric, amount numeric)
language sql stable set search_path = '' as $$
  select l.id, a.code, a.name, l.tax_code, l.tax_base, l.credit - l.debit
  from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id join finance.accounts a on a.id = l.account_id join finance.journals j on j.id = e.journal_id
  where e.entity_id = p_entity and e.status = 'posted' and l.vat_return_id is null
    and e.entry_date between coalesce((select min(starts_on) from finance.vat_returns where entity_id = p_entity and cancelled_at is null), p_first) and p_until and j.journal_type <> 'opening' and e.source_type is distinct from 'vat_return'
    and (a.code ~ '^445(2|71|6[0-6])' or (a.code like '70%' and l.tax_code is not null))
$$;

create function private.vat_credit(p_entity uuid, p_until date) returns numeric language sql stable set search_path = '' as $$
  select coalesce(sum(l.debit - l.credit), 0) from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id join finance.accounts a on a.id = l.account_id
  where e.entity_id = p_entity and e.status = 'posted' and a.code like '44567%'
    -- The balance of the year that holds the date: a closed year has carried its own into the next.
    and e.fiscal_year_id = (select id from finance.fiscal_years where entity_id = p_entity and p_until between starts_on and ends_on) and e.entry_date <= p_until
$$;

-- The form never holds a negative amount: what lowers the VAT collected goes to B5 and 21, what lowers the VAT deducted goes to 15.
create function private.vat_boxes(p_entity uuid, p_first date, p_until date, p_refund numeric) returns jsonb language plpgsql stable set search_path = '' as $$
declare b jsonb; v_due numeric; v_deducted numeric;
begin
  select jsonb_build_object(
    'A1', round(coalesce(sum(base) filter (where code like '44571%' and amount > 0), 0)), 'A3', round(coalesce(sum(base) filter (where code like '44528%' and amount > 0), 0)),
    'B2', round(coalesce(sum(base) filter (where code ~ '^4452[^8]' and amount > 0), 0)), 'B5', round(coalesce(sum(base) filter (where code ~ '^445(2|71)' and amount < 0), 0)),
    'E1', round(coalesce(sum(base) filter (where tax = 'G' and amount > 0), 0)), 'E2', round(coalesce(sum(base) filter (where tax in ('E', 'AE') and amount > 0), 0)),
    'F2', round(coalesce(sum(base) filter (where tax = 'K' and amount > 0), 0)), 'F8', round(coalesce(sum(base) filter (where code like '70%' and amount < 0), 0)),
    '08', round(coalesce(sum(amount) filter (where tax = '20' and amount > 0), 0)), '08_base', round(coalesce(sum(base) filter (where tax = '20' and amount > 0), 0)),
    '09', round(coalesce(sum(amount) filter (where tax = '5.5' and amount > 0), 0)), '09_base', round(coalesce(sum(base) filter (where tax = '5.5' and amount > 0), 0)),
    '9B', round(coalesce(sum(amount) filter (where tax = '10' and amount > 0), 0)), '9B_base', round(coalesce(sum(base) filter (where tax = '10' and amount > 0), 0)),
    'T6', round(coalesce(sum(amount) filter (where tax = '2.1' and amount > 0), 0)), 'T6_base', round(coalesce(sum(base) filter (where tax = '2.1' and amount > 0), 0)),
    '15', round(coalesce(sum(amount) filter (where code like '4456%' and amount > 0), 0)), '17', round(coalesce(sum(amount) filter (where code ~ '^4452[^8]' and amount > 0), 0)),
    '19', round(coalesce(sum(-amount) filter (where code like '44562%' and amount < 0), 0)), '20', round(coalesce(sum(-amount) filter (where code ~ '^4456[^2]' and amount < 0), 0)),
    '21', round(coalesce(sum(-amount) filter (where code ~ '^445(2|71)' and amount < 0), 0)), '22', greatest(round(private.vat_credit(p_entity, p_until)), 0)) into b
  from private.undeclared_vat(p_entity, p_first, p_until);
  v_due := (b ->> '08')::numeric + (b ->> '09')::numeric + (b ->> '9B')::numeric + (b ->> 'T6')::numeric + (b ->> '15')::numeric;
  v_deducted := (b ->> '19')::numeric + (b ->> '20')::numeric + (b ->> '21')::numeric + (b ->> '22')::numeric;
  return b || jsonb_build_object('16', v_due, '23', v_deducted, '25', greatest(v_deducted - v_due, 0), '26', p_refund, '27', greatest(v_deducted - v_due, 0) - p_refund, '28', greatest(v_due - v_deducted, 0));
end $$;

-- p_first only counts before the first return.
create function private.next_vat_start(p_entity uuid, p_first date) returns date language sql stable set search_path = '' as $$
  select coalesce((select max(ends_on) + 1 from finance.vat_returns where entity_id = p_entity and cancelled_at is null), p_first, (select min(starts_on) from finance.fiscal_years where entity_id = p_entity))
$$;

create function finance.list_vat_returns(p_tenant uuid, p_actor uuid, p_entity uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'finance.read', p_entity) or not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity) then
    raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
  return jsonb_build_object('next_start', private.next_vat_start(p_entity, null), 'first', not exists (select 1 from finance.vat_returns where entity_id = p_entity and cancelled_at is null),
    'exempt', coalesce((select vat_exempt from billing.company_profiles where entity_id = p_entity), false),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'starts_on', r.starts_on, 'ends_on', r.ends_on, 'amounts', r.amounts, 'created_at', r.created_at, 'cancelled', r.cancelled_at is not null,
        'entry_number', e.entry_number, 'is_last', r.cancelled_at is null and r.ends_on + 1 = private.next_vat_start(p_entity, null)) order by r.ends_on desc, r.created_at desc), '[]')
      from finance.vat_returns r left join finance.journal_entries e on e.id = r.entry_id where r.entity_id = p_entity));
end $$;

create function finance.preview_vat_return(p_tenant uuid, p_actor uuid, p_entity uuid, p_start date, p_until date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_first date := private.next_vat_start(p_entity, p_start);
begin
  if not private.has_permission(p_tenant, p_actor, 'finance.read', p_entity) or not exists (select 1 from core.entities where tenant_id = p_tenant and id = p_entity) then
    raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
  return jsonb_build_object('starts_on', v_first, 'ends_on', p_until, 'amounts', private.vat_boxes(p_entity, v_first, p_until, 0),
    'accounts', (select coalesce(jsonb_agg(to_jsonb(x) order by x.code), '[]') from (select code, name, sum(amount) as balance, count(*) as lines from private.undeclared_vat(p_entity, v_first, p_until) group by 1, 2) x),
    'without_rate', (select count(*) from private.undeclared_vat(p_entity, v_first, p_until) where code ~ '^445(2|71)' and tax is null),
    'drafts', (select count(*) from finance.journal_entries where entity_id = p_entity and status = 'draft' and entry_date <= p_until),
    'not_imported', (select count(*) from private.accounting_events(p_entity) v where v.event_date between v_first and p_until
      and not exists (select 1 from finance.journal_entries e where e.source_type = v.source_type and e.source_id = v.source_id)));
end $$;

-- Freezes the return and posts the entry that empties the VAT accounts. CNG does not send it to the tax administration.
create function finance.close_vat_return(p_tenant uuid, p_actor uuid, p_entity uuid, p_start date, p_until date, p_refund numeric) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_entry uuid; y finance.fiscal_years; b jsonb; v_first date; v_lines jsonb; v_credit numeric; v_gap numeric;
begin
  perform private.lock_ledger(p_tenant, p_actor, p_entity, 'finance.post');
  if (select vat_exempt from billing.company_profiles where entity_id = p_entity) then raise exception 'Cette société ne facture pas la TVA : elle n''a pas de déclaration à faire.'; end if;
  v_first := private.next_vat_start(p_entity, p_start);
  if v_first is null then raise exception 'Créez d''abord un exercice.'; end if;
  if p_until < v_first or p_until > (v_first + interval '3 months' - interval '1 day')::date then raise exception 'La période va du % à trois mois au plus.', to_char(v_first, 'DD/MM/YYYY'); end if;
  if p_until > billing.today() then raise exception 'Cette période n''est pas terminée.'; end if;
  if exists (select 1 from finance.journal_entries where entity_id = p_entity and status = 'draft' and entry_date <= p_until) then raise exception 'Il reste des brouillons à valider dans cette période.'; end if;
  if exists (select 1 from private.undeclared_vat(p_entity, v_first, p_until) where code ~ '^445(2|71)' and tax is null) then raise exception 'Une écriture de TVA collectée n''a pas de taux.'; end if;
  y := private.open_year(p_entity, p_until);
  if y.id is null then raise exception 'Le dernier jour de la période est verrouillé ou hors d''un exercice ouvert.'; end if;
  b := private.vat_boxes(p_entity, v_first, p_until, p_refund);
  if (b ->> '27')::numeric < 0 then raise exception 'Le remboursement demandé dépasse le crédit de TVA.'; end if;
  v_credit := private.vat_credit(p_entity, p_until);

  insert into finance.vat_returns (tenant_id, entity_id, starts_on, ends_on, amounts, created_by) values (p_tenant, p_entity, v_first, p_until, b, p_actor) returning id into v_id;
  select jsonb_agg(private.line(code, greatest(amount, 0), greatest(-amount, 0)) order by code) into v_lines from (
    select code, sum(amount) as amount from (
      select code, amount from private.undeclared_vat(p_entity, v_first, p_until) where code not like '70%'
      union all select '445670', -v_credit where v_credit > 0
      union all values ('445510', -(b ->> '28')::numeric), ('445670', (b ->> '27')::numeric), ('445830', (b ->> '26')::numeric)) t
    group by code having sum(amount) <> 0) x;
  if v_lines is not null then
    -- The form is in whole euros: the difference is a charge or an income.
    select sum((x ->> 'credit')::numeric - (x ->> 'debit')::numeric) into v_gap from jsonb_array_elements(v_lines) x;
    v_lines := v_lines || private.line('658000', greatest(v_gap, 0), 0) || private.line('758000', 0, greatest(-v_gap, 0));
    insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, source_type, source_id, created_by)
    select p_tenant, p_entity, id, y.id, p_until, 'TVA', p_until, 'TVA du ' || to_char(v_first, 'DD/MM/YYYY') || ' au ' || to_char(p_until, 'DD/MM/YYYY'), 'vat_return', v_id, p_actor
    from finance.journals where tenant_id = p_tenant and code = 'OD' returning id into v_entry;
    perform private.write_lines(p_tenant, v_entry, v_lines);
    perform private.post(p_tenant, p_actor, y.id, array[v_entry]);
    update finance.vat_returns set entry_id = v_entry where id = v_id;
  end if;
  update finance.journal_lines set vat_return_id = v_id where id in (select line_id from private.undeclared_vat(p_entity, v_first, p_until));
  perform private.log(p_tenant, p_actor, 'vat_return.closed', 'vat_return', v_id, jsonb_build_object('name', to_char(p_until, 'MM/YYYY'), 'due', b -> '28', 'credit', b -> '25'));
  return v_id;
end $$;

-- Only the last one: its entry is reversed and its lines go back to the next return.
create function finance.cancel_vat_return(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare r finance.vat_returns; e finance.journal_entries; y finance.fiscal_years; v_entry uuid;
begin
  select * into r from finance.vat_returns where tenant_id = p_tenant and id = p_id;
  if r.id is null then raise exception 'Déclaration introuvable.' using errcode = 'P0002'; end if;
  perform private.lock_ledger(p_tenant, p_actor, r.entity_id, 'finance.post');
  select * into r from finance.vat_returns where id = p_id;
  if r.cancelled_at is not null or r.ends_on + 1 <> private.next_vat_start(r.entity_id, null) then raise exception 'Seule la dernière déclaration peut être annulée.'; end if;
  if r.entry_id is not null then
    select * into e from finance.journal_entries where id = r.entry_id;
    y := private.open_year(r.entity_id, r.ends_on);
    if y.id is null then raise exception 'La période de cette déclaration est verrouillée.'; end if;
    insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, source_type, source_id, created_by)
    values (p_tenant, r.entity_id, e.journal_id, y.id, r.ends_on, 'TVA', r.ends_on, 'Annulation : ' || e.description, 'vat_return', gen_random_uuid(), p_actor) returning id into v_entry;
    insert into finance.journal_lines (tenant_id, journal_entry_id, position, account_id, debit, credit) select p_tenant, v_entry, position, account_id, credit, debit from finance.journal_lines where journal_entry_id = r.entry_id;
    perform private.post(p_tenant, p_actor, y.id, array[v_entry]);
  end if;
  update finance.journal_lines set vat_return_id = null where vat_return_id = p_id;
  update finance.vat_returns set cancelled_at = now() where id = p_id;
  perform private.log(p_tenant, p_actor, 'vat_return.cancelled', 'vat_return', p_id, jsonb_build_object('name', to_char(r.ends_on, 'MM/YYYY')));
end $$;

revoke all on function finance.list_vat_returns, finance.preview_vat_return, finance.close_vat_return, finance.cancel_vat_return, private.copy_vat_rule, private.stamp_issue, private.tax_line, private.document_vat, private.vat_moves,
  private.vat_move_lines, private.sale_lines, private.undeclared_vat, private.vat_credit, private.vat_boxes, private.next_vat_start from public, anon, authenticated;
grant execute on function finance.list_vat_returns, finance.preview_vat_return, finance.close_vat_return, finance.cancel_vat_return to service_role;
