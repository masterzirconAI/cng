-- Supplier credit notes and payments by parts, orders sent to the supplier by e-mail, low stock alerts, reordering, and stock that leaves with the sale.

create or replace function pg_temp.patch(p_function regproc, variadic p_pairs text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_function); i integer := 1; begin
  while i < array_length(p_pairs, 1) loop
    if position(p_pairs[i] in v) = 0 then raise exception '% has changed: %', p_function, p_pairs[i]; end if;
    v := replace(v, p_pairs[i], p_pairs[i + 1]); i := i + 2;
  end loop;
  execute v;
end $$;

-- 1. Credit notes and payments of suppliers. Amounts are always positive: the kind gives the direction.

alter table procurement.supplier_invoices add column kind text not null default 'invoice' check (kind in ('invoice', 'credit_note'));

create table procurement.supplier_payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  invoice_id uuid not null,      -- paid, or the credit note that was refunded
  credit_note_id uuid,           -- the credit note used instead of money
  amount numeric(14, 2) not null check (amount > 0),
  paid_on date not null,
  method text not null check (method in ('transfer', 'card', 'check', 'cash', 'direct_debit', 'other', 'credit_note')),
  reference text not null default '',
  voided_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, invoice_id) references procurement.supplier_invoices (tenant_id, id),
  foreign key (tenant_id, credit_note_id) references procurement.supplier_invoices (tenant_id, id),
  check ((method = 'credit_note') = (credit_note_id is not null))
);
create index on procurement.supplier_payments (tenant_id, invoice_id);
create index on procurement.supplier_payments (tenant_id, credit_note_id) where credit_note_id is not null;
create index on procurement.supplier_payments (created_by);
alter table procurement.supplier_payments enable row level security;
revoke all on procurement.supplier_payments from public, anon, authenticated;

-- The payment of an invoice paid so far keeps the identity its accounting entry refers to.
insert into procurement.supplier_payments (id, tenant_id, invoice_id, amount, paid_on, method, created_by, created_at)
select id, tenant_id, id, total, coalesce(paid_on, invoice_date), 'transfer', decided_by, coalesce(decided_at, created_at) from procurement.supplier_invoices where status = 'paid';

create function procurement.protect_payment() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if exists (select 1 from platform.tenants where id = old.tenant_id) then raise exception 'Un paiement enregistré ne peut être qu''annulé.'; end if;
    return old;
  end if;
  if old.voided_at is not null or (to_jsonb(new) - 'voided_at' - 'created_by') <> (to_jsonb(old) - 'voided_at' - 'created_by') then raise exception 'Un paiement enregistré ne peut être qu''annulé.'; end if;
  return new;
end $$;
create trigger protect before update or delete on procurement.supplier_payments for each row execute function procurement.protect_payment();

create function private.supplier_rest(i procurement.supplier_invoices) returns numeric language sql stable set search_path = '' as $$
  select i.total - coalesce(sum(amount), 0) from procurement.supplier_payments where voided_at is null and (invoice_id = i.id or credit_note_id = i.id)
$$;

-- Paid once nothing remains.
create function private.settle_supplier_invoice(p_id uuid) returns void language plpgsql set search_path = '' as $$
declare i procurement.supplier_invoices; v_last date;
begin
  select * into i from procurement.supplier_invoices where id = p_id;
  select max(paid_on) into v_last from procurement.supplier_payments where voided_at is null and (invoice_id = p_id or credit_note_id = p_id);
  if private.supplier_rest(i) = 0 then update procurement.supplier_invoices set status = 'paid', paid_on = v_last where id = p_id;
  else update procurement.supplier_invoices set status = 'approved', paid_on = null where id = p_id; end if;
end $$;

drop function procurement.pay_invoice(uuid, uuid, uuid, date);
-- Without an amount: what remains. On a credit note, the refund received from the supplier.
create function procurement.pay_invoice(p_tenant uuid, p_actor uuid, p_id uuid, p_paid_on date, p_amount numeric default null, p_method text default 'transfer', p_reference text default '') returns uuid
language plpgsql security definer set search_path = '' as $$
declare i procurement.supplier_invoices := private.lock_supplier_invoice(p_tenant, p_actor, p_id, 'finance.manage'); v_rest numeric; v_id uuid;
begin
  if i.status <> 'approved' then raise exception 'Seule une facture validée peut être payée.'; end if;
  if p_paid_on > billing.today() then raise exception 'La date du paiement est dans le futur.'; end if;
  if p_paid_on < i.invoice_date then raise exception 'Le paiement précède la facture.'; end if;
  v_rest := private.supplier_rest(i);
  if coalesce(p_amount, v_rest) > v_rest then raise exception 'Le montant dépasse le reste à payer : %.', private.euros(v_rest); end if;
  insert into procurement.supplier_payments (tenant_id, invoice_id, amount, paid_on, method, reference, created_by)
  values (p_tenant, p_id, coalesce(p_amount, v_rest), p_paid_on, p_method, p_reference, p_actor) returning id into v_id;
  perform private.settle_supplier_invoice(p_id);
  perform private.log(p_tenant, p_actor, case i.kind when 'invoice' then 'supplier_invoice.paid' else 'supplier_credit.refunded' end, 'supplier_invoice', p_id,
    jsonb_build_object('number', i.supplier_invoice_number, 'amount', coalesce(p_amount, v_rest)));
  return v_id;
end $$;

-- A credit note pays an invoice of the same supplier, as far as both allow.
create function procurement.use_credit(p_tenant uuid, p_actor uuid, p_id uuid, p_invoice uuid) returns numeric
language plpgsql security definer set search_path = '' as $$
declare c procurement.supplier_invoices; i procurement.supplier_invoices; v_amount numeric;
begin
  -- Always in the same order, so that two people cannot block each other.
  perform 1 from procurement.supplier_invoices where tenant_id = p_tenant and id in (p_id, p_invoice) order by id for update;
  c := private.lock_supplier_invoice(p_tenant, p_actor, p_id, 'finance.manage');
  i := private.lock_supplier_invoice(p_tenant, p_actor, p_invoice, 'finance.manage');
  if c.kind <> 'credit_note' or i.kind <> 'invoice' then raise exception 'Choisissez un avoir et une facture.'; end if;
  if c.supplier_id <> i.supplier_id or c.entity_id <> i.entity_id then raise exception 'L''avoir et la facture doivent être du même fournisseur et de la même société.'; end if;
  if c.status <> 'approved' or i.status <> 'approved' then raise exception 'L''avoir et la facture doivent être validés, et non soldés.'; end if;
  v_amount := least(private.supplier_rest(c), private.supplier_rest(i));
  insert into procurement.supplier_payments (tenant_id, invoice_id, credit_note_id, amount, paid_on, method, created_by)
  values (p_tenant, p_invoice, p_id, v_amount, billing.today(), 'credit_note', p_actor);
  perform private.settle_supplier_invoice(p_id);
  perform private.settle_supplier_invoice(p_invoice);
  perform private.log(p_tenant, p_actor, 'supplier_credit.used', 'supplier_invoice', p_invoice, jsonb_build_object('number', c.supplier_invoice_number, 'invoice', i.supplier_invoice_number, 'amount', v_amount));
  return v_amount;
end $$;

create function procurement.void_payment(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare p procurement.supplier_payments; i procurement.supplier_invoices;
begin
  select * into p from procurement.supplier_payments where tenant_id = p_tenant and id = p_id;
  if p.id is null then raise exception 'Paiement introuvable.' using errcode = 'P0002'; end if;
  i := private.lock_supplier_invoice(p_tenant, p_actor, p.invoice_id, 'finance.manage');
  update procurement.supplier_payments set voided_at = now() where id = p_id and voided_at is null;
  if not found then raise exception 'Ce paiement est déjà annulé.' using errcode = 'P0002'; end if;
  perform private.settle_supplier_invoice(p.invoice_id);
  if p.credit_note_id is not null then perform private.settle_supplier_invoice(p.credit_note_id); end if;
  perform private.log(p_tenant, p_actor, 'supplier_payment.voided', 'supplier_invoice', p.invoice_id, jsonb_build_object('number', i.supplier_invoice_number, 'amount', p.amount));
end $$;

select pg_temp.patch('procurement.save_invoice'::regproc,
  'p_total_ht numeric, p_total numeric)', 'p_total_ht numeric, p_total numeric, p_kind text)',
  'supplier_invoice_number, invoice_date, total, total_ht)', 'supplier_invoice_number, invoice_date, total, total_ht, kind)',
  'p_invoice_date, p_total, p_total_ht) returning', 'p_invoice_date, p_total, p_total_ht, p_kind) returning',
  'if i.document_id is not null and', 'if i.kind <> p_kind then raise exception ''Une facture ne devient pas un avoir : enregistrez un nouvel avoir.''; end if;
    if i.document_id is not null and',
  'coalesce(p_due_date, p_invoice_date + v_terms)', 'case p_kind when ''credit_note'' then p_invoice_date else coalesce(p_due_date, p_invoice_date + v_terms) end');
drop function procurement.save_invoice(uuid, uuid, uuid, uuid, uuid, uuid, text, date, date, numeric, numeric);

select pg_temp.patch('procurement.list_invoices'::regproc,
  'i.total, i.status,', 'i.total, i.status, i.kind, private.supplier_rest(i) as rest,
      (select coalesce(jsonb_agg(jsonb_build_object(''id'', p.id, ''amount'', p.amount, ''paid_on'', p.paid_on, ''method'', p.method, ''reference'', p.reference,
          ''credit_note'', (select supplier_invoice_number from procurement.supplier_invoices where id = p.credit_note_id), ''invoice'', case when p.credit_note_id = i.id then (select supplier_invoice_number from procurement.supplier_invoices where id = p.invoice_id) end)
          order by p.paid_on, p.created_at), ''[]'') from procurement.supplier_payments p where p.voided_at is null and (p.invoice_id = i.id or p.credit_note_id = i.id)) as payments,
      private.has_permission(p_tenant, p_actor, ''finance.manage'', i.entity_id) as can_void,',
  'i.status in (''received'', ''approved'') and i.due_date', 'i.kind = ''invoice'' and i.status in (''received'', ''approved'') and i.due_date',
  'select coalesce(sum(total_ht), 0) from procurement.supplier_invoices', 'select coalesce(sum(case kind when ''invoice'' then total_ht else -total_ht end), 0) from procurement.supplier_invoices');
select pg_temp.patch('private.on_supplier_invoice'::regproc, '''Facture fournisseur à valider : ''', 'case new.kind when ''invoice'' then ''Facture fournisseur à valider : '' else ''Avoir fournisseur à valider : '' end');
select pg_temp.patch('core.run_reminders'::regproc, 'where i.status = ''approved'' and i.due_date', 'where i.status = ''approved'' and i.kind = ''invoice'' and i.due_date');

-- Accounting. The VAT of services follows each payment, in proportion.

create function private.supplier_vat_share(p procurement.supplier_payments) returns numeric language sql stable set search_path = '' as $$
  select round((i.total - i.total_ht) * (b.before + p.amount) / i.total, 2) - round((i.total - i.total_ht) * b.before / i.total, 2)
  from procurement.supplier_invoices i cross join lateral (select coalesce(sum(o.amount), 0) as before from procurement.supplier_payments o
    where o.invoice_id = p.invoice_id and o.method <> 'credit_note' and o.voided_at is null and (o.created_at, o.id) < (p.created_at, p.id)) b
  where i.id = p.invoice_id
$$;

-- The same lines in the other direction.
create function private.turned(p_lines jsonb, p_turn boolean) returns jsonb language sql immutable set search_path = '' as $$
  select case when p_turn then coalesce(jsonb_agg(l || jsonb_build_object('debit', l -> 'credit', 'credit', l -> 'debit') order by n), '[]') else p_lines end from jsonb_array_elements(p_lines) with ordinality x(l, n)
$$;

create function private.supplier_payment_lines(p procurement.supplier_payments) returns jsonb language sql stable set search_path = '' as $$
  select private.turned(jsonb_build_array(private.line('401000', p.amount, 0, s.code, s.legal_name, i.id), private.line(case p.method when 'cash' then '530000' else '512000' end, 0, p.amount))
    || case when i.vat_on_payment and v.share > 0 then jsonb_build_array(private.line('445660', v.share, 0), private.line('445800', 0, v.share, '', '', i.id)) else '[]' end, i.kind = 'credit_note')
  from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id cross join lateral (select private.supplier_vat_share(p) as share) v where i.id = p.invoice_id
$$;

select pg_temp.patch('private.accounting_events'::regproc,
  'i.status in (''approved'', ''paid'')
  ), expense as (', 'i.status in (''approved'', ''paid'')
  ), settled as (
    select p as payment, p.id, p.method, p.amount, p.paid_on, p.voided_at, p.invoice_id, p.credit_note_id, i.kind, i.supplier_invoice_number, i.aux, i.who, case p.method when ''cash'' then ''CA'' else ''BQ'' end as journal,
      case i.kind when ''invoice'' then ''Règlement '' else ''Remboursement de '' end || i.who as label,
      exists (select 1 from finance.journal_entries where source_type in (''supplier_payment'', ''supplier_credit'') and source_id = p.id) as booked
    from procurement.supplier_payments p join purchase i on i.id = p.invoice_id
  ), expense as (',
  'supplier_invoice_number, ''Facture '' || who, jsonb_build_array(', 'supplier_invoice_number, case kind when ''invoice'' then ''Facture '' else ''Avoir de '' end || who, private.turned(jsonb_build_array(',
  'private.line(''445660'', total - total_ht, 0) end, private.line(''401000'', 0, total, aux, who, id)) from purchase',
    'private.line(''445660'', total - total_ht, 0) end, private.line(''401000'', 0, total, aux, who, id)), kind = ''credit_note'') from purchase',
  'union all select ''supplier_payment'', id, ''BQ'', paid_on, supplier_invoice_number, ''Règlement '' || who, jsonb_build_array(
      private.line(''401000'', total, 0, aux, who, id), private.line(''512000'', 0, total)) || case when vat_on_payment and total > total_ht
      then jsonb_build_array(private.line(''445660'', total - total_ht, 0), private.line(''445800'', 0, total - total_ht, '''', '''', id)) else ''[]'' end from purchase where status = ''paid''',
  'union all select ''supplier_payment'', id, journal, paid_on, supplier_invoice_number, label, private.supplier_payment_lines(payment) from settled where method <> ''credit_note'' and (voided_at is null or booked)
  union all select ''supplier_payment_voided'', id, journal, (voided_at at time zone ''Europe/Paris'')::date, supplier_invoice_number, label || '' annulé'', private.turned(private.supplier_payment_lines(payment), true)
    from settled where method <> ''credit_note'' and voided_at is not null and booked
  union all select case when v.back then ''supplier_credit_voided'' else ''supplier_credit'' end, id, ''OD'', case when v.back then (voided_at at time zone ''Europe/Paris'')::date else paid_on end, supplier_invoice_number,
      ''Avoir de '' || who || case when v.back then '' repris'' else '' utilisé'' end, private.turned(jsonb_build_array(private.line(''401000'', amount, 0, aux, who, invoice_id), private.line(''401000'', 0, amount, aux, who, credit_note_id)), v.back)
    from settled cross join (values (false), (true)) v(back) where method = ''credit_note'' and case when v.back then voided_at is not null and booked else voided_at is null or booked end');

-- Bank: a debit can pay a part of an invoice whose number is in its label.
select pg_temp.patch('finance.list_bank_lines'::regproc, 's.legal_name as name, i.total as balance', 's.legal_name as name, private.supplier_rest(i) as balance',
  'i.status = ''approved'' and i.total = -l.amount and', 'i.status = ''approved'' and i.kind = ''invoice'' and (private.supplier_rest(i) = -l.amount or (private.supplier_rest(i) > -l.amount and strpos(lower(l.label), lower(i.supplier_invoice_number)) > 0)) and');
select pg_temp.patch('finance.pay_from_bank_line'::regproc, 'if not exists (select 1 from procurement.supplier_invoices where tenant_id = p_tenant and entity_id = b.entity_id and id = p_invoice and total = -l.amount) then
      raise exception ''Le montant n''''est pas celui de la facture.''; end if;
    v_type := ''supplier_payment''; v_source := p_invoice;
    perform procurement.pay_invoice(p_tenant, p_actor, p_invoice, l.operation_date);',
  'if not exists (select 1 from procurement.supplier_invoices where tenant_id = p_tenant and entity_id = b.entity_id and id = p_invoice and kind = ''invoice'') then raise exception ''Facture introuvable.'' using errcode = ''P0002''; end if;
    v_type := ''supplier_payment'';
    v_source := procurement.pay_invoice(p_tenant, p_actor, p_invoice, l.operation_date, -l.amount, ''transfer'', left(l.label, 100));');

-- Reports: a credit note counts as less.
select pg_temp.patch('reports.run'::regproc, '(select coalesce(sum(total_ht), 0) from procurement.supplier_invoices i', '(select coalesce(sum(case kind when ''invoice'' then total_ht else -total_ht end), 0) from procurement.supplier_invoices i',
  'sum(total_ht) as invoiced, sum(total) filter (where status <> ''paid'') as to_pay from procurement.supplier_invoices', 'sum(case kind when ''invoice'' then total_ht else -total_ht end) as invoiced,
          sum(case kind when ''invoice'' then private.supplier_rest(si) else -private.supplier_rest(si) end) as to_pay from procurement.supplier_invoices si');
create or replace view reports.src_supplier_invoices with (security_invoker = true) as
  select i.tenant_id, i.entity_id, i.invoice_date as day, i.supplier_invoice_number as number, s.legal_name as supplier, i.invoice_date, i.due_date, i.paid_on,
    case i.status when 'received' then 'À valider' when 'approved' then 'À payer' when 'rejected' then 'Refusée' else 'Payée' end as status,
    (i.total_ht * k.sign)::numeric(14, 2) as total_ht, (i.total - i.total_ht) * k.sign as total_vat, (i.total * k.sign)::numeric(14, 2) as total,
    case i.kind when 'invoice' then 'Facture' else 'Avoir' end as kind, case when i.status <> 'rejected' then private.supplier_rest(i) * k.sign else 0 end as rest
  from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id cross join lateral (select case i.kind when 'invoice' then 1 else -1 end as sign) k;

insert into reports.fields (source, key, label, kind, position, additive, choices) values
  ('supplier_invoices', 'kind', 'Type', 'text', 73, false, '{Facture,Avoir}'), ('supplier_invoices', 'rest', 'Reste à payer', 'money', 74, true, null);

-- 2. The order as a PDF, sent to the supplier

alter table billing.mailings alter column document_id drop not null, add column purchase_order_id uuid, add foreign key (tenant_id, purchase_order_id) references procurement.purchase_orders (tenant_id, id),
  add check (num_nonnulls(document_id, purchase_order_id) = 1);
create index on billing.mailings (tenant_id, purchase_order_id) where purchase_order_id is not null;

-- Without p_actor, for the worker.
create function procurement.order_document(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o procurement.purchase_orders;
begin
  select * into o from procurement.purchase_orders where tenant_id = p_tenant and id = p_id;
  if o.id is null or (p_actor is not null and not private.has_permission(p_tenant, p_actor, 'procurement.read', o.entity_id)) then raise exception 'Commande introuvable.' using errcode = 'P0002'; end if;
  if o.status in ('draft', 'submitted', 'rejected', 'cancelled') then raise exception 'Seule une commande validée peut être envoyée.'; end if;
  if not exists (select 1 from billing.company_profiles where entity_id = o.entity_id) then raise exception 'Renseignez d''abord les informations de votre société dans les paramètres de facturation.'; end if;
  return jsonb_build_object('number', o.order_number, 'order_date', o.order_date, 'expected_date', o.expected_date, 'notes', o.notes, 'total_ht', o.total_ht, 'total', o.total,
    'buyer', (select to_jsonb(p) from billing.company_profiles p where entity_id = o.entity_id),
    'supplier', (select jsonb_build_object('name', legal_name, 'address', coalesce(address ->> 'line', ''), 'postal_code', coalesce(address ->> 'postal_code', ''), 'city', coalesce(address ->> 'city', ''),
      'country_code', country_code, 'siren', siren, 'vat_number', coalesce(vat_number, '')) from procurement.suppliers where id = o.supplier_id),
    'lines', (select jsonb_agg(jsonb_build_object('sku', (select sku from inventory.products where id = l.product_id), 'description', l.description, 'quantity', l.quantity, 'unit', l.unit, 'unit_price', l.unit_price, 'vat_rate', l.tax_rate,
      'total_ht', round(l.quantity * l.unit_price, 2)) order by l.position) from procurement.purchase_order_lines l where l.purchase_order_id = o.id));
end $$;

create function procurement.send_order(p_tenant uuid, p_actor uuid, p_id uuid, p_recipient text, p_subject text, p_body text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o procurement.purchase_orders := private.lock_order(p_tenant, p_actor, p_id); v_id uuid;
begin
  perform private.require_right(p_tenant, p_actor, 'procurement.manage', 'procurement', o.entity_id);
  perform procurement.order_document(p_tenant, p_actor, p_id);
  perform private.mail_ready();
  if exists (select 1 from billing.mailings where purchase_order_id = p_id and status in ('queued', 'sending')) then raise exception 'Un envoi est déjà en cours pour cette commande.'; end if;
  if (select count(*) from billing.mailings where tenant_id = p_tenant and created_at > now() - interval '1 day') >= 500 then raise exception 'La limite de 500 envois par jour est atteinte.'; end if;
  insert into billing.mailings (tenant_id, purchase_order_id, recipient, subject, body, created_by) values (p_tenant, p_id, trim(p_recipient), trim(p_subject), trim(p_body), p_actor) returning id into v_id;
  if o.status = 'approved' then perform procurement.advance_order(p_tenant, p_actor, p_id, 'order'); end if;
  perform private.log(p_tenant, p_actor, 'purchase_order.mailed', 'purchase_order', p_id, jsonb_build_object('number', o.order_number, 'recipient', trim(p_recipient)));
  return v_id;
end $$;

select pg_temp.patch('billing.claim_mailing'::regproc, 'select * into d from billing.document_overview where id = m.document_id;',
  'if m.purchase_order_id is not null then
      select * into o from procurement.purchase_orders where id = m.purchase_order_id;
      if o.status = ''cancelled'' then update billing.mailings set status = ''cancelled'' where id = m.id; continue; end if;
      if m.attempts >= 5 then
        update billing.mailings set status = ''failed'' where id = m.id;
        perform private.notify_holders(m.tenant_id, ''procurement.manage'', o.entity_id, null, ''orders'', ''E-mail non envoyé : '' || o.order_number, ''Destinataire : '' || m.recipient, ''mailing_failed:'' || m.id);
        continue;
      end if;
      update billing.mailings set status = ''sending'', attempts = attempts + 1, next_at = now() + make_interval(mins => 10 * (attempts + 1)) where id = m.id returning * into m;
      return jsonb_build_object(''id'', m.id, ''attempt'', m.attempts, ''tenant_id'', m.tenant_id, ''order_id'', m.purchase_order_id, ''recipient'', m.recipient, ''subject'', m.subject, ''body'', m.body,
        ''sender'', (select legal_name from billing.company_profiles where entity_id = o.entity_id), ''reply_to'', (select email from billing.company_profiles where entity_id = o.entity_id), ''copy'', private.setting_on(m.tenant_id, ''billing.copy_to_company''));
    end if;
    select * into d from billing.document_overview where id = m.document_id;',
  'd billing.document_overview;', 'd billing.document_overview; o procurement.purchase_orders;');
select pg_temp.patch('procurement.get_order'::regproc, '''order_date'', o.order_date,', '''supplier_email'', (select email from procurement.suppliers where id = o.supplier_id), ''company'', (select legal_name from billing.company_profiles where entity_id = o.entity_id),
    ''mails'', (select coalesce(jsonb_agg(jsonb_build_object(''id'', m.id, ''recipient'', m.recipient, ''status'', m.status, ''created_at'', m.created_at, ''sent_at'', m.sent_at) order by m.created_at desc), ''[]'') from billing.mailings m where m.purchase_order_id = o.id),
    ''order_date'', o.order_date,', '''total'', i.total, ''status'', i.status)', '''total'', i.total, ''status'', i.status, ''kind'', i.kind)');

-- 3. Stock: alert, reordering, and the link with what is sold

alter table inventory.products add column supplier_id uuid, add column order_quantity numeric(16, 3) not null default 0 check (order_quantity >= 0),
  add foreign key (tenant_id, supplier_id) references procurement.suppliers (tenant_id, id);
create index on inventory.products (tenant_id, supplier_id) where supplier_id is not null;

drop function inventory.save_product(uuid, uuid, uuid, text, text, text, numeric, boolean);
create function inventory.save_product(p_tenant uuid, p_actor uuid, p_id uuid, p_sku text, p_name text, p_unit text, p_min_quantity numeric, p_is_active boolean, p_supplier uuid default null, p_order_quantity numeric default 0) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id;
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'inventory.manage', 'inventory');
  if exists (select 1 from inventory.products where tenant_id = p_tenant and sku = p_sku and id is distinct from p_id) then raise exception 'Cette référence est déjà utilisée.'; end if;
  if not p_is_active and exists (select 1 from inventory.stock_balances where tenant_id = p_tenant and product_id = p_id and quantity_on_hand > 0) then raise exception 'Cet article est encore en stock.'; end if;
  if p_supplier is not null and not exists (select 1 from procurement.suppliers where tenant_id = p_tenant and id = p_supplier) then raise exception 'Fournisseur introuvable.' using errcode = 'P0002'; end if;
  if p_id is null then
    insert into inventory.products (tenant_id, sku, name) values (p_tenant, p_sku, p_name) returning id into v_id;
  end if;
  update inventory.products set sku = p_sku, name = p_name, unit_of_measure = p_unit, min_quantity = p_min_quantity, is_active = p_is_active, supplier_id = p_supplier, order_quantity = p_order_quantity
  where tenant_id = p_tenant and id = v_id;
  if not found then raise exception 'Article introuvable.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'stock_item.saved', 'stock_item', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;
select pg_temp.patch('core.import_file'::regproc, '(d ->> ''is_active'')::boolean)', '(d ->> ''is_active'')::boolean, (d ->> ''supplier_id'')::uuid, coalesce((d ->> ''order_quantity'')::numeric, 0))');
select pg_temp.patch('inventory.overview'::regproc, '''min_quantity'', p.min_quantity,', '''min_quantity'', p.min_quantity, ''supplier_id'', p.supplier_id, ''order_quantity'', p.order_quantity,
        ''on_order'', (select coalesce(sum(l.quantity - l.received_quantity), 0) from procurement.purchase_order_lines l join procurement.purchase_orders o on o.id = l.purchase_order_id
          where l.product_id = p.id and o.status in (''draft'', ''submitted'', ''approved'', ''ordered'', ''partially_received'') and private.has_permission(p_tenant, p_actor, ''inventory.read'', o.entity_id)),',
  '(select coalesce(jsonb_agg(jsonb_build_object(''id'', id, ''entity_id'', entity_id, ''code'', code,', '(select coalesce(jsonb_agg(jsonb_build_object(''id'', id, ''entity_id'', entity_id, ''can_order'', private.has_permission(p_tenant, p_actor, ''procurement.manage'', entity_id), ''code'', code,');

-- Each article below its minimum, less what is already on order, in one draft per supplier.
create function procurement.restock(p_tenant uuid, p_actor uuid, p_entity uuid) returns integer
language plpgsql security definer set search_path = '' as $$
declare s record; v_count integer := 0;
begin
  perform private.require_right(p_tenant, p_actor, 'procurement.manage', 'procurement', p_entity);
  perform private.require_right(p_tenant, p_actor, 'inventory.read', 'inventory', p_entity);
  perform private.check_entity(p_tenant, p_entity);
  for s in select x.supplier_id, jsonb_agg(jsonb_build_object('product_id', x.id, 'description', x.name, 'quantity', greatest(x.missing, x.order_quantity), 'unit', x.unit_of_measure,
      'unit_price', coalesce(x.price, 0), 'vat_rate', coalesce(x.vat, 20)) order by x.name) as lines
    from (select p.*, last.unit_price as price, last.tax_rate as vat, p.min_quantity
        - (select coalesce(sum(b.quantity_on_hand), 0) from inventory.stock_balances b where b.product_id = p.id)
        - (select coalesce(sum(l.quantity - l.received_quantity), 0) from procurement.purchase_order_lines l join procurement.purchase_orders o on o.id = l.purchase_order_id
            where l.product_id = p.id and o.status in ('draft', 'submitted', 'approved', 'ordered', 'partially_received')) as missing
      from inventory.products p join procurement.suppliers f on f.id = p.supplier_id and f.is_active
      left join lateral (select l.unit_price, l.tax_rate from procurement.purchase_order_lines l join procurement.purchase_orders o on o.id = l.purchase_order_id
        where l.product_id = p.id and o.supplier_id = p.supplier_id and o.status in ('ordered', 'partially_received', 'received') order by o.order_date desc, o.created_at desc limit 1) last on true
      where p.tenant_id = p_tenant and p.is_active) x
    where x.missing > 0 group by x.supplier_id loop
    perform procurement.save_order(p_tenant, p_actor, null, p_entity, s.supplier_id, billing.today(), null, '', s.lines);
    v_count := v_count + 1;
  end loop;
  if v_count = 0 then raise exception 'Rien à commander : aucun article sous son minimum n''a de fournisseur habituel, ou tout est déjà en commande.'; end if;
  return v_count;
end $$;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('stock.low_alert', 'tenant', 'Achats et stock', 20, 'Prévenir quand un article passe sous son minimum', 'Les personnes qui gèrent le stock reçoivent une notification.', 'boolean', 'true', null, null),
  ('stock.leave_on_sale', 'tenant', 'Achats et stock', 21, 'Sortir du stock à l''émission de la facture', 'Pour les produits reliés à un article. S''il n''y en a pas assez, la facture n''est pas émise.', 'boolean', 'true', null, null);

-- Told once, by the movement that crosses the minimum.
select pg_temp.patch('private.move_stock'::regproc, 'returning id into v_id;', 'returning id into v_id;
  if p_from is not null and (p_to is null or p_to = p_from) and private.setting_on(p_tenant, ''stock.low_alert'') then
    perform private.notify_holders(p_tenant, ''inventory.manage'', w.entity_id, null, ''stock'', ''Stock bas : '' || p.name, trim_scale(q.total) || '' en stock, minimum '' || trim_scale(p.min_quantity), ''stock_low:'' || v_id)
    from inventory.products p join inventory.warehouses w on w.id = p_from
      cross join lateral (select sum(s.quantity_on_hand) as total from inventory.stock_balances s where s.product_id = p_product) q
    where p.id = p_product and p.is_active and q.total < p.min_quantity and q.total + p_quantity >= p.min_quantity;
  end if;');

alter table billing.products add column stock_item_id uuid, add foreign key (tenant_id, stock_item_id) references inventory.products (tenant_id, id);
create index on billing.products (tenant_id, stock_item_id) where stock_item_id is not null;
alter table billing.products add unique (tenant_id, id);
alter table billing.document_lines add column product_id uuid, add foreign key (tenant_id, product_id) references billing.products (tenant_id, id);
create index on billing.document_lines (tenant_id, product_id) where product_id is not null;
alter table inventory.stock_movements add column invoice_id uuid, add foreign key (tenant_id, invoice_id) references billing.documents (tenant_id, id);
create index on inventory.stock_movements (tenant_id, invoice_id) where invoice_id is not null;

select pg_temp.patch('billing.save_product'::regproc, 'begin
', 'begin
  if r.stock_item_id is not null and not exists (select 1 from inventory.products where tenant_id = p_tenant and id = r.stock_item_id) then raise exception ''Article introuvable.'' using errcode = ''P0002''; end if;
  if r.stock_item_id is not null and r.item_kind <> ''goods'' then raise exception ''Un service ne sort pas du stock : choisissez la nature « Bien ».''; end if;
', 'vat_rate = r.vat_rate, archived', 'vat_rate = r.vat_rate, stock_item_id = r.stock_item_id, archived');
select pg_temp.patch('billing.save_document'::regproc, 'unit_price, discount_percent, vat_rate)', 'unit_price, discount_percent, product_id, vat_rate)',
  'coalesce((l ->> ''discount_percent'')::numeric, 0),', 'coalesce((l ->> ''discount_percent'')::numeric, 0), (select id from billing.products where tenant_id = p_tenant and id = (l ->> ''product_id'')::uuid),');
select pg_temp.patch('billing.copy_lines'::regproc, 'unit_price, discount_percent, vat_rate)', 'unit_price, discount_percent, vat_rate, product_id)', 'unit_price, discount_percent, vat_rate
  from', 'unit_price, discount_percent, vat_rate, product_id
  from');

-- What the invoice sells leaves the warehouses of its company, in the order of their codes.
create function private.stock_out(p_tenant uuid, p_actor uuid, d billing.documents, p_number text) returns void
language plpgsql set search_path = '' as $$
declare x record; b record; v_left numeric; v_take numeric; v_move uuid;
begin
  if not private.tenant_has_feature(p_tenant, 'inventory') or not private.setting_on(p_tenant, 'stock.leave_on_sale') then return; end if;
  for x in select i.id, i.name, sum(l.quantity) as quantity from billing.document_lines l join billing.products p on p.id = l.product_id join inventory.products i on i.id = p.stock_item_id and i.is_active
      where l.document_id = d.id group by i.id, i.name order by i.id loop
    perform 1 from inventory.products where id = x.id for update;
    v_left := x.quantity;
    for b in select s.warehouse_id, s.quantity_on_hand - s.quantity_reserved as free from inventory.stock_balances s join inventory.warehouses w on w.id = s.warehouse_id
        where s.product_id = x.id and w.entity_id = d.entity_id and w.is_active and s.quantity_on_hand > s.quantity_reserved order by w.code loop
      v_take := least(v_left, b.free);
      v_move := private.move_stock(p_tenant, p_actor, x.id, b.warehouse_id, null, 'issue', v_take, null, 'Facture ' || p_number, null);
      update inventory.stock_movements set invoice_id = d.id where id = v_move;
      v_left := v_left - v_take;
      exit when v_left = 0;
    end loop;
    if v_left > 0 then raise exception 'Stock insuffisant pour « % » : il en manque %. Enregistrez la réception, ou corrigez l''inventaire.', x.name, trim_scale(v_left); end if;
  end loop;
end $$;
select pg_temp.patch('billing.issue_document'::regproc, 'perform private.log(p_tenant, p_actor, d.kind || ''.issued''', 'if d.kind = ''invoice'' then perform private.stock_out(p_tenant, p_actor, d, v_number); end if;
  perform private.log(p_tenant, p_actor, d.kind || ''.issued''');

revoke all on function private.supplier_rest(procurement.supplier_invoices), private.settle_supplier_invoice(uuid), procurement.protect_payment(), private.supplier_vat_share(procurement.supplier_payments), private.turned(jsonb, boolean),
  private.supplier_payment_lines(procurement.supplier_payments), private.stock_out(uuid, uuid, billing.documents, text),
  procurement.pay_invoice(uuid, uuid, uuid, date, numeric, text, text), procurement.use_credit(uuid, uuid, uuid, uuid), procurement.void_payment(uuid, uuid, uuid),
  procurement.save_invoice(uuid, uuid, uuid, uuid, uuid, uuid, text, date, date, numeric, numeric, text), procurement.order_document(uuid, uuid, uuid), procurement.send_order(uuid, uuid, uuid, text, text, text),
  procurement.restock(uuid, uuid, uuid), inventory.save_product(uuid, uuid, uuid, text, text, text, numeric, boolean, uuid, numeric) from public, anon, authenticated;
grant execute on function procurement.pay_invoice(uuid, uuid, uuid, date, numeric, text, text), procurement.use_credit(uuid, uuid, uuid, uuid), procurement.void_payment(uuid, uuid, uuid),
  procurement.save_invoice(uuid, uuid, uuid, uuid, uuid, uuid, text, date, date, numeric, numeric, text), procurement.order_document(uuid, uuid, uuid), procurement.send_order(uuid, uuid, uuid, text, text, text),
  procurement.restock(uuid, uuid, uuid), inventory.save_product(uuid, uuid, uuid, text, text, text, numeric, boolean, uuid, numeric) to service_role;
