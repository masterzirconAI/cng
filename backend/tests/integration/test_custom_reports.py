"""Reports that people build themselves."""
from datetime import date

import pytest

from .conftest import HT, TTC, execute
from .test_crm import desk  # noqa: F401
from .test_reports import sold  # noqa: F401

TODAY = date.today().isoformat()


def ask(api, source, *columns, status=200, entity=None, **kw):
    columns = [c if isinstance(c, dict) else {"field": c} for c in columns]
    return api("POST", f"/reports/custom/run{f'?entity_id={entity}' if entity else ''}", {"source": source, "columns": columns} | kw, status)


def test_every_source_and_field_can_be_read(desk):  # noqa: F811
    sources = desk.admin("GET", "/reports/custom")["sources"]
    assert len(sources) == 15
    for s in sources:
        keys = [f["key"] for f in s["fields"]]
        for i in range(0, len(keys), 15):
            found = ask(desk.admin, s["code"], *keys[i:i + 15], period="this_year")
            assert [c["label"] for c in found["columns"]] == [f["label"] for f in s["fields"][i:i + 15]]
    # What the interface offers as a choice is what the views write.
    assert execute("select count(*) from reports.fields where choices is not null and not (choices[1] = any (string_to_array(replace(pg_get_viewdef(('reports.src_' || source)::regclass), '''', ','), ',')))") == 0


def test_a_list_and_a_grouped_report(sold):  # noqa: F811
    found = ask(sold.accountant, "invoices", "customer", "issue_date", "payment", "total_ht", "entity")
    assert found["rows"][0][:4] == ["=Martin", TODAY, "À régler", HT] and found["totals"] == {"3": HT} and not found["grouped"]
    found = ask(sold.accountant, "invoices", {"field": "issue_date", "by": "month"}, {"field": "total_ttc", "total": "sum"}, {"field": "total_ttc", "total": "avg"}, count=True)
    assert found["rows"] == [[TODAY[:7], TTC, TTC, 1]] and found["totals"] == {"1": TTC, "3": 1}
    assert [c["label"] for c in found["columns"]] == ["Date (mois)", "Total TTC", "Total TTC (moyenne)", "Nombre"]
    assert ask(sold.accountant, "invoices", count=True)["rows"] == [[1]]
    lines = ask(sold.accountant, "invoice_lines", "description", "total_ht", sort=1, descending=True)["rows"]
    assert lines == sorted(lines, key=lambda r: -r[1]) and round(sum(r[1] for r in lines), 2) == HT


def test_filters_and_periods(sold):  # noqa: F811
    def count(*filters, **kw):
        return ask(sold.accountant, "invoices", count=True, filters=[dict(zip(("field", "test", "value"), f)) for f in filters], **kw)["rows"][0][0]
    assert count(("customer", "contains", "MART")) == 1 and count(("customer", "is", "=martin")) == 1 and count(("customer", "is_not", "=Martin")) == 0
    assert count(("total_ht", "at_least", "1000"), ("total_ht", "at_most", "1300.5")) == 1 and count(("total_ht", "at_least", "5000")) == 0
    assert count(("issue_date", "is", TODAY)) == 1 and count(("city", "empty")) == 0 and count(("city", "not_empty")) == 1
    assert count(("customer", "is", "x' or true --")) == 0
    for period, n in {"this_month": 1, "this_quarter": 1, "this_year": 1, "last_12_months": 1, "last_month": 0, "last_quarter": 0, "last_year": 0}.items():
        assert count(period=period) == n, period
    assert count(period="custom", **{"from": TODAY, "to": TODAY}) == 1 and count(period="custom", **{"from": "2020-01-01", "to": "2020-12-31"}) == 0


@pytest.mark.parametrize("wrong", [
    {"source": "users"}, {"columns": [{"field": "tenant_id"}]}, {"columns": [{"field": "number); drop table x; --"}]}, {"columns": []},
    {"columns": [{"field": "customer", "total": "sum"}]}, {"columns": [{"field": "customer", "by": "month"}]}, {"columns": [{"field": "issue_date", "total": "avg"}]},
    {"filters": [{"field": "total_ht", "test": "is", "value": "abc"}]}, {"filters": [{"field": "total_ht", "test": "contains", "value": "1"}]}, {"filters": [{"field": "customer", "test": "at_least", "value": "1"}]},
    {"sort": 5}, {"period": "custom"}, {"period": "custom", "from": "2026-02-01", "to": "2026-01-01"}, {"other": 1},
])
def test_a_wrong_definition_is_refused(sold, wrong):  # noqa: F811
    body = {"source": "invoices", "columns": [{"field": "customer"}]} | wrong
    sold.admin("POST", "/reports/custom/run", body, 422)
    sold.admin("POST", "/reports/custom", {"name": "Faux", "definition": body}, 422)


def test_rights_follow_the_reader(sold):  # noqa: F811
    lyon = sold.admin("POST", "/entities", {"code": "LYON", "name": "Lyon"})["id"]
    local = sold.account("accountant", lyon)
    ask(sold.employee, "invoices", "number", status=403)
    ask(sold.accountant, "employees", "employee", status=403)
    assert "Ressources humaines" not in {s["domain"] for s in sold.accountant("GET", "/reports/custom")["sources"]}
    assert ask(local, "invoices", "number")["rows"] == [] and ask(sold.accountant, "invoices", "number", entity=lyon)["rows"] == []
    ask(local, "invoices", "number", entity=sold.entity, status=403)

    body = {"name": "Ventes", "definition": {"source": "invoices", "columns": [{"field": "customer"}, {"field": "total_ht", "total": "sum"}], "period": "this_year", "chart": True}}
    mine = sold.accountant("POST", "/reports/custom", body)["id"]
    assert [r["name"] for r in sold.accountant("GET", "/reports/custom")["items"]] == ["Ventes"] and local("GET", "/reports/custom")["items"] == []
    local("DELETE", f"/reports/custom/{mine}", status=404)
    sold.accountant("PUT", f"/reports/custom/{mine}", body | {"shared": True}, 204)
    [seen] = local("GET", "/reports/custom")["items"]
    assert not seen["mine"] and seen["definition"]["columns"][1]["total"] == "sum"
    assert local("POST", "/reports/custom/run", seen["definition"], 200)["rows"] == []  # Lyon only: sharing a report shares no data
    assert sold.employee("GET", "/reports/custom") == {"sources": [], "items": []}
    local("PUT", f"/reports/custom/{mine}", body, 404)
    local("DELETE", f"/reports/custom/{mine}", status=404)
    sold.admin("DELETE", f"/reports/custom/{mine}", status=204)
    assert execute("select string_agg(action, ' ' order by occurred_at) from audit.events where resource_id = %s", mine) == "report.saved report.deleted"


def test_the_file_for_a_spreadsheet(sold):  # noqa: F811
    text = sold.accountant("POST", "/reports/custom/csv", {"source": "invoices", "columns": [{"field": "customer"}, {"field": "total_ht"}]}, 200).decode()
    assert text == "\ufeffClient;Total HT\r\n'=Martin;1226,97\r\n"
