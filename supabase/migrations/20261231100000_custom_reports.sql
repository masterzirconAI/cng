-- Reports that people build themselves: a source, columns, totals, filters and a period.
-- Each source is a view with tenant_id, entity_id and day, and one column per field. Only what `reports.fields` lists can be asked for.

create table reports.sources (
  code text primary key,
  domain text not null,
  label text not null,
  permission text not null,
  day_label text,  -- what the period applies to. Null: the source describes the present
  position integer not null
);
create table reports.fields (
  source text not null references reports.sources(code) on delete cascade,
  key text not null,
  label text not null,
  kind text not null check (kind in ('text', 'date', 'money', 'number')),
  position integer not null,
  additive boolean not null default false,  -- a unit price is not
  choices text[],
  primary key (source, key)
);
create table reports.saved (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  name text not null check (length(name) between 1 and 120),
  definition jsonb not null,
  shared boolean not null default false,
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on reports.saved (tenant_id, created_by);
create index on reports.saved (created_by);
alter table reports.sources enable row level security;
alter table reports.fields enable row level security;
alter table reports.saved enable row level security;

create view reports.src_invoices with (security_invoker = true) as
  select d.tenant_id, d.entity_id, d.issue_date as day, d.number, case d.kind when 'credit_note' then 'Avoir' else 'Facture' end as kind, d.customer_name as customer, c.city, c.postal_code, c.country_code::text as country,
    d.issue_date, d.due_date, case d.payment_status when 'to_refund' then 'À rembourser' when 'settled' then 'Réglée' when 'overdue' then 'En retard' when 'partial' then 'Réglée en partie' when 'unpaid' then 'À régler' end as payment,
    s.sign * d.total_ht as total_ht, s.sign * d.total_vat as total_vat, s.sign * d.total_ttc as total_ttc, d.paid, d.balance
  from billing.document_overview d join billing.customers c on c.id = d.customer_id cross join lateral (select case d.kind when 'credit_note' then -1 else 1 end as sign) s
  where d.status = 'issued' and d.kind in ('invoice', 'credit_note');
create view reports.src_invoice_lines with (security_invoker = true) as
  select d.tenant_id, d.entity_id, d.issue_date as day, d.number, d.customer_name as customer, d.issue_date, l.description, case l.item_kind when 'goods' then 'Bien' else 'Service' end as item_kind, l.unit,
    s.sign * l.quantity as quantity, l.unit_price, l.discount_percent, l.vat_rate, s.sign * l.total_ht as total_ht
  from billing.document_lines l join billing.document_overview d on d.id = l.document_id cross join lateral (select case d.kind when 'credit_note' then -1 else 1 end as sign) s
  where d.status = 'issued' and d.kind in ('invoice', 'credit_note');
create view reports.src_quotes with (security_invoker = true) as
  select d.tenant_id, d.entity_id, coalesce(d.issue_date, d.created_at::date) as day, d.number, d.customer_name as customer, d.issue_date,
    case d.status when 'draft' then 'Brouillon' when 'issued' then 'Envoyé' when 'accepted' then 'Accepté' else 'Refusé' end as status, d.total_ht, d.total_ttc
  from billing.document_overview d where d.kind = 'quote';
create view reports.src_payments with (security_invoker = true) as
  select p.tenant_id, d.entity_id, p.paid_on as day, d.number, d.customer_name as customer, p.paid_on,
    case p.method when 'transfer' then 'Virement' when 'card' then 'Carte' when 'check' then 'Chèque' when 'cash' then 'Espèces' when 'direct_debit' then 'Prélèvement' else 'Autre' end as method, p.reference, p.amount
  from billing.payments p join billing.document_overview d on d.id = p.invoice_id where p.voided_at is null;
create view reports.src_expenses with (security_invoker = true) as
  select x.tenant_id, e.entity_id, x.expense_date as day, private.employee_name(e) as employee, dep.name as department, x.expense_date,
    case x.category when 'transport' then 'Transport' when 'meal' then 'Repas' when 'lodging' then 'Hébergement' when 'supplies' then 'Fournitures' when 'mileage' then 'Frais kilométriques' else 'Autre' end as category, x.description,
    case x.status when 'submitted' then 'En attente' when 'approved' then 'Accepté' when 'rejected' then 'Refusé' else 'Remboursé' end as status, x.amount
  from finance.expenses x join hr.employees e on e.id = x.employee_id left join core.departments dep on dep.id = e.department_id where x.status <> 'draft';
create view reports.src_accounting with (security_invoker = true) as
  select l.tenant_id, j.entity_id, j.entry_date as day, j.entry_date, k.name as journal, j.entry_number::numeric as entry_number, j.piece_ref, a.code as account, a.name as account_name, l.aux_name, coalesce(l.label, j.description) as label,
    case j.status when 'posted' then 'Validée' else 'Brouillon' end as status, l.debit, l.credit, l.debit - l.credit as balance
  from finance.journal_lines l join finance.journal_entries j on j.id = l.journal_entry_id join finance.journals k on k.id = j.journal_id join finance.accounts a on a.id = l.account_id;
create view reports.src_purchase_orders with (security_invoker = true) as
  select o.tenant_id, o.entity_id, o.order_date as day, o.order_number, s.legal_name as supplier, o.order_date, o.expected_date,
    case o.status when 'draft' then 'Brouillon' when 'submitted' then 'À valider' when 'approved' then 'Validée' when 'rejected' then 'Refusée' when 'ordered' then 'Commandée' when 'partially_received' then 'Reçue en partie'
      when 'received' then 'Reçue' else 'Annulée' end as status, o.total_ht, o.total
  from procurement.purchase_orders o join procurement.suppliers s on s.id = o.supplier_id;
create view reports.src_supplier_invoices with (security_invoker = true) as
  select i.tenant_id, i.entity_id, i.invoice_date as day, i.supplier_invoice_number as number, s.legal_name as supplier, i.invoice_date, i.due_date, i.paid_on,
    case i.status when 'received' then 'À valider' when 'approved' then 'À payer' when 'rejected' then 'Refusée' else 'Payée' end as status, i.total_ht, i.total - i.total_ht as total_vat, i.total
  from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id;
create view reports.src_stock with (security_invoker = true) as
  select b.tenant_id, w.entity_id, null::date as day, p.sku, p.name as product, w.name as warehouse, b.quantity_on_hand as quantity, p.min_quantity,
    case when b.quantity_on_hand < p.min_quantity then 'Oui' else 'Non' end as below_minimum, b.average_cost, round(b.quantity_on_hand * b.average_cost, 2) as value
  from inventory.stock_balances b join inventory.warehouses w on w.id = b.warehouse_id join inventory.products p on p.id = b.product_id;
-- A transfer leaves one warehouse and enters another: one row for each, so that totals stay right for each entity.
create view reports.src_stock_movements with (security_invoker = true) as
  select m.tenant_id, w.entity_id, (m.occurred_at at time zone 'Europe/Paris')::date as day, (m.occurred_at at time zone 'Europe/Paris')::date as moved_on, p.sku, p.name as product, w.name as warehouse,
    case m.movement_type when 'receipt' then 'Réception' when 'entry' then 'Entrée' when 'issue' then 'Sortie' when 'transfer' then 'Transfert' else 'Inventaire' end as movement, m.reason,
    x.sign * m.quantity as quantity, m.unit_cost, round(x.sign * m.quantity * m.unit_cost, 2) as value
  from inventory.stock_movements m join inventory.products p on p.id = m.product_id
    cross join lateral (values (m.from_warehouse_id, -1), (m.to_warehouse_id, 1)) x(warehouse_id, sign) join inventory.warehouses w on w.id = x.warehouse_id;
create view reports.src_employees with (security_invoker = true) as
  select e.tenant_id, e.entity_id, null::date as day, e.employee_number, private.employee_name(e) as employee, d.name as department, e.job_title, e.hire_date, e.termination_date,
    case e.status::text when 'active' then 'Actif' when 'on_leave' then 'Absence longue' when 'inactive' then 'Inactif' else 'Parti' end as status, e.weekly_hours, 1::numeric as headcount
  from hr.employees e left join core.departments d on d.id = e.department_id;
create view reports.src_leave with (security_invoker = true) as
  select l.tenant_id, e.entity_id, l.start_date as day, private.employee_name(e) as employee, d.name as department, t.name as type, l.start_date, l.end_date,
    case l.status::text when 'submitted' then 'En attente' when 'approved' then 'Accepté' when 'rejected' then 'Refusé' else 'Annulé' end as status, l.requested_days as days
  from hr.leave_requests l join hr.employees e on e.id = l.employee_id join hr.leave_types t on t.id = l.leave_type_id left join core.departments d on d.id = e.department_id where l.status <> 'draft';
create view reports.src_hours with (security_invoker = true) as
  select t.tenant_id, e.entity_id, t.work_date as day, private.employee_name(e) as employee, d.name as department, t.work_date, p.code as project_code, p.name as project, c.name as customer, t.description,
    case s.status::text when 'draft' then 'Brouillon' when 'submitted' then 'En attente' when 'approved' then 'Accepté' else 'Refusé' end as status, t.hours
  from time_tracking.time_entries t join time_tracking.timesheets s on s.id = t.timesheet_id join hr.employees e on e.id = s.employee_id left join core.departments d on d.id = e.department_id
    left join projects.projects p on p.id = t.project_id left join billing.customers c on c.id = p.customer_id;
create view reports.src_opportunities with (security_invoker = true) as
  select o.tenant_id, o.entity_id, (o.created_at at time zone 'Europe/Paris')::date as day, o.name, c.name as customer, private.email_of(o.owner_user_id) as owner,
    case o.stage when 'qualification' then 'À qualifier' when 'proposal' then 'Proposition' when 'negotiation' then 'Négociation' when 'won' then 'Gagnée' else 'Perdue' end as stage, o.lost_reason,
    (o.created_at at time zone 'Europe/Paris')::date as created_on, o.expected_close, (o.closed_at at time zone 'Europe/Paris')::date as closed_on, o.probability, o.expected_value as amount, round(o.expected_value * o.probability / 100, 2) as weighted
  from crm.opportunities o left join billing.customers c on c.id = o.customer_id;
create view reports.src_tasks with (security_invoker = true) as
  select t.tenant_id, p.entity_id, (t.created_at at time zone 'Europe/Paris')::date as day, p.code as project_code, p.name as project, c.name as customer, t.title, private.email_of(t.assignee_user_id) as assignee,
    case t.status when 'todo' then 'À faire' when 'in_progress' then 'En cours' else 'Terminée' end as status, case t.priority when 'low' then 'Basse' when 'normal' then 'Normale' else 'Haute' end as priority,
    (t.created_at at time zone 'Europe/Paris')::date as created_on, t.due_at as due_on, (t.completed_at at time zone 'Europe/Paris')::date as completed_on, case when t.status <> 'done' and t.due_at < billing.today() then 'Oui' else 'Non' end as late
  from projects.tasks t join projects.projects p on p.id = t.project_id left join billing.customers c on c.id = p.customer_id;

insert into reports.sources (position, code, domain, label, permission, day_label) values
  (1, 'invoices', 'Finance', 'Factures et avoirs', 'finance.read', 'Date de la facture'), (2, 'invoice_lines', 'Finance', 'Lignes de facture', 'finance.read', 'Date de la facture'),
  (3, 'quotes', 'Finance', 'Devis', 'finance.read', 'Date du devis'), (4, 'payments', 'Finance', 'Règlements reçus', 'finance.read', 'Date du règlement'),
  (5, 'expenses', 'Finance', 'Notes de frais', 'finance.read', 'Date de la dépense'), (6, 'accounting', 'Finance', 'Écritures comptables', 'finance.read', 'Date de l''écriture'),
  (7, 'purchase_orders', 'Achats', 'Commandes fournisseurs', 'procurement.read', 'Date de la commande'), (8, 'supplier_invoices', 'Achats', 'Factures fournisseurs', 'procurement.read', 'Date de la facture'),
  (9, 'stock', 'Stock', 'Stock actuel', 'inventory.read', null), (10, 'stock_movements', 'Stock', 'Mouvements de stock', 'inventory.read', 'Date du mouvement'),
  (11, 'employees', 'Ressources humaines', 'Salariés', 'hr.employee.manage', null), (12, 'leave', 'Ressources humaines', 'Congés et absences', 'hr.employee.manage', 'Premier jour'),
  (13, 'hours', 'Ressources humaines', 'Heures saisies', 'hr.employee.manage', 'Jour travaillé'),
  (14, 'opportunities', 'CRM', 'Opportunités', 'crm.read', 'Date de création'), (15, 'tasks', 'Projets', 'Tâches', 'projects.read', 'Date de création');

-- source, key, label, kind (+ : can be added up), choices
insert into reports.fields (source, position, key, label, kind, additive, choices)
select split_part(f, '|', 1), n, split_part(f, '|', 2), split_part(f, '|', 3), rtrim(split_part(f, '|', 4), '+'), f like '%+%', string_to_array(nullif(split_part(f, '|', 5), ''), ',')
from unnest(array[
  'invoices|number|Numéro|text', 'invoices|kind|Type|text|Facture,Avoir', 'invoices|customer|Client|text', 'invoices|city|Ville|text', 'invoices|postal_code|Code postal|text', 'invoices|country|Pays|text',
  'invoices|issue_date|Date|date', 'invoices|due_date|Échéance|date', 'invoices|payment|Règlement|text|À régler,Réglée en partie,Réglée,En retard,À rembourser',
  'invoices|total_ht|Total HT|money+', 'invoices|total_vat|TVA|money+', 'invoices|total_ttc|Total TTC|money+', 'invoices|paid|Déjà réglé|money+', 'invoices|balance|Reste à régler|money+',
  'invoice_lines|number|Facture|text', 'invoice_lines|customer|Client|text', 'invoice_lines|issue_date|Date|date', 'invoice_lines|description|Désignation|text', 'invoice_lines|item_kind|Nature|text|Bien,Service', 'invoice_lines|unit|Unité|text',
  'invoice_lines|quantity|Quantité|number+', 'invoice_lines|unit_price|Prix unitaire HT|money', 'invoice_lines|discount_percent|Remise (%)|number', 'invoice_lines|vat_rate|Taux de TVA (%)|number', 'invoice_lines|total_ht|Total HT|money+',
  'quotes|number|Numéro|text', 'quotes|customer|Client|text', 'quotes|issue_date|Date|date', 'quotes|status|Statut|text|Brouillon,Envoyé,Accepté,Refusé', 'quotes|total_ht|Total HT|money+', 'quotes|total_ttc|Total TTC|money+',
  'payments|number|Facture|text', 'payments|customer|Client|text', 'payments|paid_on|Date|date', 'payments|method|Moyen|text|Virement,Carte,Chèque,Espèces,Prélèvement,Autre', 'payments|reference|Référence|text', 'payments|amount|Montant|money+',
  'expenses|employee|Salarié|text', 'expenses|department|Service|text', 'expenses|expense_date|Date|date', 'expenses|category|Catégorie|text|Transport,Repas,Hébergement,Fournitures,Frais kilométriques,Autre', 'expenses|description|Description|text',
  'expenses|status|Statut|text|En attente,Accepté,Refusé,Remboursé', 'expenses|amount|Montant TTC|money+',
  'accounting|entry_date|Date|date', 'accounting|journal|Journal|text', 'accounting|entry_number|Numéro d''écriture|number', 'accounting|piece_ref|Pièce|text', 'accounting|account|Compte|text', 'accounting|account_name|Intitulé du compte|text',
  'accounting|aux_name|Tiers|text', 'accounting|label|Libellé|text', 'accounting|status|Statut|text|Brouillon,Validée', 'accounting|debit|Débit|money+', 'accounting|credit|Crédit|money+', 'accounting|balance|Débit moins crédit|money+',
  'purchase_orders|order_number|Numéro|text', 'purchase_orders|supplier|Fournisseur|text', 'purchase_orders|order_date|Date|date', 'purchase_orders|expected_date|Livraison prévue|date',
  'purchase_orders|status|Statut|text|Brouillon,À valider,Validée,Refusée,Commandée,Reçue en partie,Reçue,Annulée', 'purchase_orders|total_ht|Total HT|money+', 'purchase_orders|total|Total TTC|money+',
  'supplier_invoices|number|Numéro|text', 'supplier_invoices|supplier|Fournisseur|text', 'supplier_invoices|invoice_date|Date|date', 'supplier_invoices|due_date|Échéance|date', 'supplier_invoices|paid_on|Payée le|date',
  'supplier_invoices|status|Statut|text|À valider,À payer,Refusée,Payée', 'supplier_invoices|total_ht|Total HT|money+', 'supplier_invoices|total_vat|TVA|money+', 'supplier_invoices|total|Total TTC|money+',
  'stock|sku|Référence|text', 'stock|product|Article|text', 'stock|warehouse|Entrepôt|text', 'stock|quantity|Quantité|number+', 'stock|min_quantity|Stock minimum|number', 'stock|below_minimum|Sous le minimum|text|Oui,Non', 'stock|average_cost|Coût moyen|money', 'stock|value|Valeur|money+',
  'stock_movements|moved_on|Date|date', 'stock_movements|sku|Référence|text', 'stock_movements|product|Article|text', 'stock_movements|warehouse|Entrepôt|text', 'stock_movements|movement|Mouvement|text|Réception,Entrée,Sortie,Transfert,Inventaire',
  'stock_movements|reason|Motif|text', 'stock_movements|quantity|Quantité|number+', 'stock_movements|unit_cost|Coût unitaire|money', 'stock_movements|value|Valeur|money+',
  'employees|employee_number|Matricule|text', 'employees|employee|Salarié|text', 'employees|department|Service|text', 'employees|job_title|Poste|text', 'employees|hire_date|Entrée|date', 'employees|termination_date|Sortie|date',
  'employees|status|Statut|text|Actif,Absence longue,Inactif,Parti', 'employees|weekly_hours|Heures par semaine|number+', 'employees|headcount|Effectif|number+',
  'leave|employee|Salarié|text', 'leave|department|Service|text', 'leave|type|Type|text', 'leave|start_date|Premier jour|date', 'leave|end_date|Dernier jour|date', 'leave|status|Statut|text|En attente,Accepté,Refusé,Annulé', 'leave|days|Jours|number+',
  'hours|employee|Salarié|text', 'hours|department|Service|text', 'hours|work_date|Jour|date', 'hours|project_code|Code du projet|text', 'hours|project|Projet|text', 'hours|customer|Client|text', 'hours|description|Description|text',
  'hours|status|Statut|text|Brouillon,En attente,Accepté,Refusé', 'hours|hours|Heures|number+',
  'opportunities|name|Opportunité|text', 'opportunities|customer|Client|text', 'opportunities|owner|Suivie par|text', 'opportunities|stage|Étape|text|À qualifier,Proposition,Négociation,Gagnée,Perdue', 'opportunities|lost_reason|Raison de la perte|text',
  'opportunities|created_on|Créée le|date', 'opportunities|expected_close|Fin prévue|date', 'opportunities|closed_on|Conclue le|date', 'opportunities|probability|Probabilité (%)|number', 'opportunities|amount|Montant HT|money+', 'opportunities|weighted|Montant probable|money+',
  'tasks|project_code|Code du projet|text', 'tasks|project|Projet|text', 'tasks|customer|Client|text', 'tasks|title|Tâche|text', 'tasks|assignee|Confiée à|text', 'tasks|status|Statut|text|À faire,En cours,Terminée', 'tasks|priority|Priorité|text|Basse,Normale,Haute',
  'tasks|created_on|Créée le|date', 'tasks|due_on|Échéance|date', 'tasks|completed_on|Terminée le|date', 'tasks|late|En retard|text|Oui,Non'
]) with ordinality x(f, n);
insert into reports.fields (source, position, key, label, kind) select code, 1000, 'entity', 'Société', 'text' from reports.sources;

-- What this person can build with, and the reports they can open.
create function reports.custom(p_tenant uuid, p_actor uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object(
    'sources', (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'domain', s.domain, 'label', s.label, 'permission', s.permission, 'day_label', s.day_label,
        'fields', (select jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'kind', f.kind, 'choices', f.choices) order by f.position) from reports.fields f where f.source = s.code)) order by s.position), '[]')
      from reports.sources s where private.has_permission_somewhere(p_tenant, p_actor, s.permission)),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'definition', r.definition, 'shared', r.shared, 'mine', r.created_by = p_actor, 'author', private.email_of(r.created_by), 'updated_at', r.updated_at) order by lower(r.name), r.id), '[]')
      from reports.saved r join reports.sources s on s.code = r.definition ->> 'source'
      where r.tenant_id = p_tenant and (r.shared or r.created_by = p_actor) and private.has_permission_somewhere(p_tenant, p_actor, s.permission)));
end $$;

-- p_definition: {source, columns: [{field, by, total}], count, filters: [{field, test, value}], sort, descending, period, from, to}
-- A column with a total (sum, avg, min, max), or `count`, groups the rows by the other columns. Rows come back as lists, in the order of the columns.
create function reports.query(p_tenant uuid, p_actor uuid, p_definition jsonb, p_entity uuid, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  s reports.sources; f reports.fields; x jsonb; v_in uuid[]; v_today date := billing.today(); v_from date; v_to date; v_period text := coalesce(p_definition ->> 'period', 'all');
  v_grouped boolean; v_column text; v_kind text; v_label text; v_value text; v_columns jsonb := '[]'; v_select text[] := '{}'; v_group text[] := '{}'; v_totals text[] := '{}'; v_where text; n integer := 0; v_sort integer; r jsonb;
begin
  perform private.require_member(p_tenant, p_actor);
  select * into s from reports.sources where code = p_definition ->> 'source';
  if s.code is null then raise exception 'Source de données inconnue.'; end if;
  v_in := array(select id from core.entities where tenant_id = p_tenant and (p_entity is null or id = p_entity) and private.has_permission(p_tenant, p_actor, s.permission, id));
  if cardinality(v_in) = 0 then raise exception 'not_authorized' using errcode = '42501'; end if;
  v_grouped := coalesce((p_definition ->> 'count')::boolean, false) or exists (select 1 from jsonb_array_elements(p_definition -> 'columns') c where c ->> 'total' is not null);

  for x in select c from jsonb_array_elements(p_definition -> 'columns') c loop
    select * into f from reports.fields where source = s.code and key = x ->> 'field';
    if f.key is null then raise exception 'Colonne inconnue : %', x ->> 'field'; end if;
    v_column := format('t.%I', f.key); v_kind := f.kind; v_label := f.label;
    if x ->> 'by' is not null then
      if f.kind <> 'date' or x ->> 'total' is not null then raise exception 'La colonne « % » ne se regroupe pas par période.', f.label; end if;
      v_column := case x ->> 'by' when 'month' then format('to_char(%s, ''YYYY-MM'')', v_column) when 'quarter' then format('to_char(%s, ''YYYY "T"Q'')', v_column) when 'year' then format('to_char(%s, ''YYYY'')', v_column) end;
      v_kind := case x ->> 'by' when 'month' then 'month' else 'text' end;
      v_label := v_label || case x ->> 'by' when 'month' then ' (mois)' when 'quarter' then ' (trimestre)' else ' (année)' end;
    end if;
    if x ->> 'total' is not null then
      if f.kind = 'text' or (f.kind = 'date' and x ->> 'total' in ('sum', 'avg')) or (x ->> 'total' = 'sum' and not f.additive) then raise exception 'Ce calcul n''est pas possible sur « % ».', f.label; end if;
      v_column := case x ->> 'total' when 'sum' then format('sum(%s)', v_column) when 'avg' then format('round(avg(%s), 2)', v_column) when 'min' then format('min(%s)', v_column) when 'max' then format('max(%s)', v_column) end;
      v_label := v_label || case x ->> 'total' when 'sum' then '' when 'avg' then ' (moyenne)' when 'min' then ' (minimum)' else ' (maximum)' end;
    elsif v_grouped then
      v_group := v_group || v_column;
    end if;
    if v_column is null then raise exception 'Regroupement ou calcul inconnu.'; end if;
    v_select := v_select || format('%s as c%s', v_column, n);
    if f.additive and (x ->> 'total' = 'sum' or not v_grouped) then v_totals := v_totals || format('%L, sum(c%s)', n, n); end if;
    v_columns := v_columns || jsonb_build_object('label', v_label, 'type', v_kind, 'measure', x ->> 'total' is not null);
    n := n + 1;
  end loop;
  if coalesce((p_definition ->> 'count')::boolean, false) then
    v_select := v_select || format('count(*) as c%s', n); v_totals := v_totals || format('%L, sum(c%s)', n, n);
    v_columns := v_columns || jsonb_build_object('label', 'Nombre', 'type', 'integer', 'measure', true); n := n + 1;
  end if;
  if n = 0 then raise exception 'Choisissez au moins une colonne.'; end if;

  v_where := format('t.tenant_id = %L and t.entity_id = any (%L::uuid[])', p_tenant, v_in);
  if s.day_label is not null and v_period <> 'all' then
    if v_period = 'custom' then v_from := (p_definition ->> 'from')::date; v_to := (p_definition ->> 'to')::date;
    elsif v_period = 'last_12_months' then v_from := date_trunc('month', v_today) - interval '11 months'; v_to := v_today;
    else
      v_column := split_part(v_period, '_', 2);  -- this_month, last_quarter…
      if v_column not in ('month', 'quarter', 'year') or split_part(v_period, '_', 1) not in ('this', 'last') then raise exception 'Période inconnue.'; end if;
      v_from := date_trunc(v_column, v_today) - case when v_period like 'last%' then (case v_column when 'quarter' then '3 months' else '1 ' || v_column end)::interval else interval '0' end;
      v_to := v_from + (case v_column when 'quarter' then '3 months' else '1 ' || v_column end)::interval - interval '1 day';
    end if;
    if v_from is null or v_to is null or v_to < v_from then raise exception 'La période est incorrecte.'; end if;
    v_where := v_where || format(' and t.day between %L and %L', v_from, v_to);
  end if;
  for x in select c from jsonb_array_elements(coalesce(p_definition -> 'filters', '[]')) c loop
    select * into f from reports.fields where source = s.code and key = x ->> 'field';
    if f.key is null then raise exception 'Colonne inconnue : %', x ->> 'field'; end if;
    v_column := format('t.%I', f.key); v_value := coalesce(x ->> 'value', '');
    if x ->> 'test' in ('is', 'is_not', 'at_least', 'at_most') and f.kind <> 'text' then
      begin
        v_value := case f.kind when 'date' then v_value::date::text else v_value::numeric::text end;
      exception when others then raise exception 'La valeur du filtre « % » est incorrecte.', f.label; end;
    end if;
    v_value := case x ->> 'test'
      when 'is' then case f.kind when 'text' then format('lower(%s) = lower(%L)', v_column, v_value) else format('%s = %L', v_column, v_value) end
      when 'is_not' then case f.kind when 'text' then format('lower(%s) is distinct from lower(%L)', v_column, v_value) else format('%s is distinct from %L', v_column, v_value) end
      when 'at_least' then case when f.kind <> 'text' then format('%s >= %L', v_column, v_value) end
      when 'at_most' then case when f.kind <> 'text' then format('%s <= %L', v_column, v_value) end
      when 'contains' then case when f.kind = 'text' then format('position(lower(%L) in lower(%s)) > 0', v_value, v_column) end
      when 'empty' then case when f.kind = 'text' then format('coalesce(%s, '''') = ''''', v_column) else format('%s is null', v_column) end
      when 'not_empty' then case when f.kind = 'text' then format('coalesce(%s, '''') <> ''''', v_column) else format('%s is not null', v_column) end end;
    if v_value is null then raise exception 'Ce filtre n''est pas possible sur « % ».', f.label; end if;
    v_where := v_where || ' and ' || v_value;
  end loop;

  v_sort := (p_definition ->> 'sort')::integer;
  if v_sort is not null and v_sort not between 0 and n - 1 then raise exception 'Le tri vise une colonne qui n''existe pas.'; end if;
  execute format('with q as materialized (select %s from (select v.*, e.name as entity from reports.%I v join core.entities e on e.id = v.entity_id) t where %s %s)
      select jsonb_build_object(''total_rows'', (select count(*) from q), ''totals'', (select jsonb_build_object(%s) from q),
        ''rows'', (select coalesce(jsonb_agg(jsonb_build_array(%s) order by o), ''[]'') from (select q.*, row_number() over (order by %s %s) as o from q order by o limit %s) z))',
    array_to_string(v_select, ', '), 'src_' || s.code, v_where, case when v_grouped and cardinality(v_group) > 0 then 'group by ' || array_to_string(v_group, ', ') else '' end,
    array_to_string(v_totals, ', '), (select string_agg('c' || i, ', ' order by i) from generate_series(0, n - 1) i),
    case when v_sort is not null then format('c%s %s nulls last, ', v_sort, case when (p_definition ->> 'descending')::boolean then 'desc' else 'asc' end) else '' end,
    (select string_agg('c' || i, ', ' order by i) from generate_series(0, n - 1) i), p_limit) into r;
  return r || jsonb_build_object('columns', v_columns, 'grouped', v_grouped, 'from', v_from, 'to', v_to);
end $$;

create function reports.save_custom(p_tenant uuid, p_actor uuid, p_id uuid, p_name text, p_definition jsonb, p_shared boolean) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; r reports.saved;
begin
  perform reports.query(p_tenant, p_actor, p_definition, null, 1);  -- refuses what cannot run, and who has no right on the source
  if p_id is null then
    perform pg_advisory_xact_lock(hashtextextended('reports' || p_tenant || p_actor, 0));
    if (select count(*) from reports.saved where tenant_id = p_tenant and created_by = p_actor) >= 100 then raise exception 'Vous avez déjà 100 rapports. Supprimez-en un d''abord.'; end if;
    insert into reports.saved (tenant_id, name, definition, shared, created_by) values (p_tenant, p_name, p_definition, p_shared, p_actor) returning id into v_id;
  else
    select * into r from reports.saved where id = p_id and tenant_id = p_tenant and created_by = p_actor for update;
    if r.id is null then raise exception 'Rapport introuvable.' using errcode = 'P0002'; end if;
    update reports.saved set name = p_name, definition = p_definition, shared = p_shared, updated_at = now() where id = p_id returning id into v_id;
  end if;
  if p_shared or r.shared then perform private.log(p_tenant, p_actor, 'report.saved', 'report', v_id, jsonb_build_object('name', p_name, 'shared', p_shared)); end if;
  return v_id;
end $$;

-- One's own reports, or a shared one for who manages the company.
create function reports.delete_custom(p_tenant uuid, p_actor uuid, p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare r reports.saved;
begin
  perform private.require_member(p_tenant, p_actor);
  delete from reports.saved where id = p_id and tenant_id = p_tenant and (created_by = p_actor or (shared and private.has_permission(p_tenant, p_actor, 'tenant.manage'))) returning * into r;
  if r.id is null then raise exception 'Rapport introuvable.' using errcode = 'P0002'; end if;
  if r.shared then perform private.log(p_tenant, p_actor, 'report.deleted', 'report', p_id, jsonb_build_object('name', r.name)); end if;
end $$;

revoke all on all tables in schema reports from public, anon, authenticated, service_role;
revoke all on function reports.custom, reports.query, reports.save_custom, reports.delete_custom from public, anon, authenticated;
grant execute on function reports.custom, reports.query, reports.save_custom, reports.delete_custom to service_role;
