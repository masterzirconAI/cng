"""Supabase cuts an answer after 1,000 rows, without an error: the lists must go on."""
from .conftest import execute


def test_more_than_a_thousand_customers(company):
    api = company("accountant")
    execute("insert into billing.customers (tenant_id, name, address, postal_code, city) select %s, 'Client ' || n, '1 rue', '75001', 'Paris' from generate_series(1, 2050) n", company.tenant)
    items = api("GET", "/customers")["items"]
    assert len({i["id"] for i in items}) == len(items) == 2050 and [i["name"] for i in items] == sorted(i["name"] for i in items)
