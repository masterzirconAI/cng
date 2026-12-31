"""Smart Workflow and Smart Structure: structures, their records, circuits on them, and the two agents that prepare them."""
import pytest

from .conftest import execute, first_entity
from .test_ai import ai, server  # noqa: F401
from .test_workflow import decide, notices, role, waiting

FIELDS = [
    {"code": "item", "label": "Matériel", "kind": "text", "required": True},
    {"code": "price", "label": "Prix", "kind": "amount"},
    {"code": "urgency", "label": "Urgence", "kind": "choice", "options": ["Normale", "Haute"]},
    {"code": "needed_on", "label": "Pour le", "kind": "date"},
    {"code": "new", "label": "Neuf", "kind": "boolean"},
    {"code": "holder", "label": "Pour qui", "kind": "person"},
]


def structure(api, status=201, **values):
    found = api("POST", "/structures", {"name": "Demande de matériel", "fields": FIELDS, "amount_field": "price"} | values, status)
    return found.get("id")


@pytest.fixture
def smart(staff, company):
    class Smart:
        admin, ana, bob, accountant = staff("tenant_admin"), staff("employee"), staff("employee"), staff("accountant")
        entity = company.entity

        def add(self, api, id, data=None, status=201, **kw):
            return api("POST", f"/structures/{id}/records", {"entity_id": self.entity, "data": data or {"item": "Écran"}} | kw, status)

        def records(self, api, id, query=""):
            return api("GET", f"/structures/{id}/records{query}")["items"]
    return Smart()


def test_fill_in_correct_and_search(smart):
    id = structure(smart.admin)
    data = {"item": " Écran 27 pouces ", "price": "249.90", "urgency": "Haute", "needed_on": "2027-01-15", "new": True, "holder": smart.bob.user}
    record = smart.add(smart.ana, id, data)["id"]
    found, = smart.records(smart.ana, id)
    assert (found["number"], found["title"], found["status"], found["can_edit"]) == (1, "Écran 27 pouces", "open", True)
    assert found["shown"]["price"] == "249,90 €" and found["shown"]["needed_on"] == "15/01/2027" and found["shown"]["new"] == "Oui" and "@" in found["shown"]["holder"]
    path = f"/structures/{id}/records/{record}"
    smart.ana("PUT", path, {"entity_id": smart.entity, "data": {"item": "Clavier"}})
    found = smart.ana("GET", path)
    assert found["title"] == "Clavier" and found["data"]["price"] is None and found["data"]["new"] is False
    smart.add(smart.ana, id, {"item": "Souris"})
    assert [r["title"] for r in smart.records(smart.ana, id, "?search=souri")] == ["Souris"]
    assert len(smart.records(smart.ana, id, "?limit=1")) == 1
    assert smart.records(smart.ana, id, "?status=approved") == []
    smart.ana("DELETE", path, status=204)
    assert smart.add(smart.ana, id) and [r["number"] for r in smart.records(smart.ana, id)] == [3, 2]  # a number is never used again


@pytest.mark.parametrize("data", [{}, {"item": ""}, {"item": "x" * 201}, {"item": "a", "price": "12.345"}, {"item": "a", "price": "abc"}, {"item": "a", "urgency": "Autre"}, {"item": "a", "needed_on": "2027-02-30"},
                                  {"item": "a", "needed_on": "demain"}, {"item": "a", "holder": "x"}, {"item": "a", "holder": "00000000-0000-0000-0000-000000000000"}, {"item": {"a": 1}}, {"item": "a", "new": "peut-être"}])
def test_wrong_values(smart, data):
    id = structure(smart.admin)
    smart.ana("POST", f"/structures/{id}/records", {"entity_id": smart.entity, "data": data}, 422)


def test_who_sees_and_adds(smart):
    id = structure(smart.admin)
    record = smart.add(smart.ana, id)["id"]
    path = f"/structures/{id}/records/{record}"
    assert smart.records(smart.bob, id) == [] and len(smart.records(smart.admin, id)) == 1  # each person sees their own, managers see all
    smart.bob("GET", path, status=404)
    smart.bob("PUT", path, {"entity_id": smart.entity, "data": {"item": "x"}}, 404)
    smart.bob("DELETE", path, status=404)
    body = {"name": "Demande de matériel", "fields": FIELDS, "amount_field": "price"}
    smart.admin("PUT", f"/structures/{id}", body | {"read_access": "roles", "read_roles": [role("accountant")], "write_roles": [role("employee")]})
    assert len(smart.records(smart.accountant, id)) == 1 and smart.records(smart.bob, id) == []
    assert smart.accountant("GET", f"/structures/{id}/records")["items"][0]["can_edit"] is False
    smart.add(smart.accountant, id, status=403)
    smart.accountant("GET", f"/structures/{id}/choices", status=403)
    smart.accountant("DELETE", path, status=403)
    assert smart.accountant("GET", "/structures")[0]["entities"] == [] and len(smart.ana("GET", "/structures")[0]["entities"]) == 1
    smart.admin("PUT", f"/structures/{id}", body | {"read_access": "everyone"})
    smart.bob("PUT", path, {"entity_id": smart.entity, "data": {"item": "Vu par tous"}})
    # Switched off: readable, no longer filled in.
    smart.admin("PUT", f"/structures/{id}", body | {"is_active": False})
    smart.add(smart.ana, id, status=422)
    assert smart.records(smart.ana, id)[0]["can_edit"] is False


def test_only_managers_build_and_companies_are_apart(smart, platform):
    for api in (smart.ana, smart.accountant):
        structure(api, 403)
        api("GET", "/structures/builder", status=403)
    id = structure(smart.admin)
    record = smart.add(smart.ana, id)["id"]
    structure(smart.admin, 422)  # the same name
    other = platform("POST", "/tenants", {"legal_name": "Autre", "slug": f"s-{id}", "package_code": "MEDIUM"})["id"]
    execute("""with m as (insert into iam.tenant_memberships (tenant_id, user_id, status) values (%s, %s, 'active') returning id, tenant_id)
        insert into iam.member_roles (tenant_id, membership_id, role_id) select m.tenant_id, m.id, r.id from m, iam.roles r where r.code = 'tenant_admin'""", other, smart.admin.user)
    base = f"/api/v1/tenants/{other}"
    http = smart.admin.http
    assert http.get(f"{base}/structures").json() == []
    assert http.get(f"{base}/structures/{id}/records").status_code == 404
    assert http.get(f"{base}/structures/{id}/records/{record}").status_code == 404
    assert http.put(f"{base}/structures/{id}", json={"name": "Pris", "fields": FIELDS}).status_code == 404
    assert http.post(f"{base}/structures", json={"name": "Lien", "fields": [{"code": "a", "label": "A", "kind": "link", "structure_id": id}]}).status_code == 422
    assert http.post(f"{base}/structures/{id}/records", json={"entity_id": first_entity(other), "data": {"item": "x"}}).status_code == 404
    smart.add(smart.admin, id, entity_id=first_entity(other), status=404)
    execute("update licensing.subscriptions set package_id = (select id from licensing.packages where code = 'STARTER') where tenant_id = %s", smart.admin.base.split("/")[-1])
    structure(smart.admin, 403, name="Autre")
    smart.add(smart.ana, id, status=403)
    assert len(smart.records(smart.ana, id)) == 1


def test_one_entity_does_not_see_another(smart, staff):
    second = smart.admin("POST", "/entities", {"code": "B", "name": "Filiale", "country_code": "FR", "currency": "EUR"})["id"]
    local = staff("employee", second)
    id = structure(smart.admin, read_access="everyone")
    smart.add(smart.ana, id)
    assert smart.records(local, id) == []
    assert [e["name"] for e in local("GET", "/structures")[0]["entities"]] == ["Filiale"]
    smart.add(local, id, status=403)
    smart.add(local, id, entity_id=second)
    assert len(smart.records(smart.ana, id)) == 2


def test_a_change_keeps_the_data(smart):
    id = structure(smart.admin)
    record = smart.add(smart.ana, id, {"item": "Écran", "price": "10"})["id"]
    changed = [FIELDS[0] | {"kind": "number"}, *FIELDS[1:]]
    smart.admin("PUT", f"/structures/{id}", {"name": "Demande", "fields": changed}, 422)
    smart.admin("PUT", f"/structures/{id}", {"name": "Demande", "fields": [FIELDS[0] | {"label": "Objet"}]})
    smart.ana("PUT", f"/structures/{id}/records/{record}", {"entity_id": smart.entity, "data": {"item": "Écran 2"}})
    assert smart.ana("GET", f"/structures/{id}/records/{record}")["data"]["price"] == 10  # hidden, not lost
    smart.admin("DELETE", f"/structures/{id}", status=422)
    empty = structure(smart.admin, name="Vide")
    smart.admin("DELETE", f"/structures/{empty}", status=204)


@pytest.mark.parametrize("values", [{"fields": []}, {"fields": [FIELDS[0], FIELDS[0]]}, {"fields": [FIELDS[2] | {"options": []}]}, {"fields": [FIELDS[0] | {"kind": "link"}]}, {"amount_field": "item"},
                                    {"read_access": "roles"}, {"fields": [FIELDS[0] | {"code": "Été"}]}])
def test_wrong_structures(smart, values):
    structure(smart.admin, 422, **values)


def test_links_follow_the_rights(smart):
    cars = structure(smart.admin, name="Véhicules", amount_field=None, fields=[FIELDS[0]])
    car = smart.add(smart.admin, cars, {"item": "Kangoo"})["id"]
    trips = structure(smart.admin, name="Trajets", amount_field=None, fields=[FIELDS[0], {"code": "car", "label": "Véhicule", "kind": "link", "structure_id": cars}], read_access="everyone")
    assert smart.ana("GET", f"/structures/{trips}/choices")["links"]["car"] == []
    smart.add(smart.ana, trips, {"item": "Lyon", "car": car}, 422)
    smart.add(smart.admin, trips, {"item": "Lyon", "car": car})
    assert smart.records(smart.admin, trips)[0]["shown"]["car"] == "n° 1 Kangoo"
    assert smart.records(smart.ana, trips)[0]["shown"]["car"] == "n° 1"  # the title stays private
    smart.admin("DELETE", f"/structures/{cars}", status=422)


def test_records_follow_a_circuit(smart):
    id = structure(smart.admin)
    step = {"name": "Compta", "kind": "person", "user_id": smart.accountant.user}
    body = {"name": "Achats", "subject": "record", "structure_id": id, "minimum": 100, "steps": [step, {"name": "Direction", "kind": "role", "role_id": role("tenant_admin")}]}
    smart.admin("POST", "/approvals/circuits", body)
    smart.admin("POST", "/approvals/circuits", body | {"structure_id": None}, 422)
    other = structure(smart.admin, name="Sans montant", amount_field=None)
    smart.admin("POST", "/approvals/circuits", body | {"structure_id": other}, 422)
    small = smart.add(smart.ana, id, {"item": "Câble", "price": 9})["id"]
    assert smart.ana("GET", f"/structures/{id}/records/{small}")["status"] == "open"
    big = smart.add(smart.ana, id, {"item": "Serveur", "price": 1500})["id"]
    smart.add(smart.ana, other)
    path = f"/structures/{id}/records/{big}"
    request, = waiting(smart.accountant)
    assert request["title"] == "Demande de matériel n° 2" and "Prix : 1500,00 €" in request["detail"]
    decide(smart.accountant, request)
    # A correction starts again from the first step.
    smart.ana("PUT", path, {"entity_id": smart.entity, "data": {"item": "Serveur", "price": 1200}})
    assert waiting(smart.admin) == []
    decide(smart.accountant, waiting(smart.accountant)[0])
    assert smart.ana("GET", path)["status"] == "pending"
    assert decide(smart.admin, waiting(smart.admin)[0])["status"] == "approved"
    assert smart.ana("GET", path)["status"] == "approved" and "Demande de matériel n° 2 : validée" in notices(smart.ana)
    smart.ana("PUT", path, {"entity_id": smart.entity, "data": {"item": "Autre"}}, 422)
    smart.ana("DELETE", path, status=422)
    # Refused, corrected, then removed.
    third = f"/structures/{id}/records/{smart.add(smart.ana, id, {'item': 'Drone', 'price': 900})['id']}"
    decide(smart.accountant, waiting(smart.accountant)[0], False, comment="Pas utile")
    assert smart.ana("GET", third)["decision_comment"] == "Pas utile"
    smart.ana("PUT", third, {"entity_id": smart.entity, "data": {"item": "Drone", "price": 500}})
    assert len(waiting(smart.accountant)) == 1
    smart.ana("DELETE", third, status=204)
    assert waiting(smart.accountant) == []


def test_models_of_prompts(smart):
    models = smart.admin("GET", "/structures/builder")["models"]
    assert {m["kind"] for m in models} == {"workflow", "structure"} and not any(m["own"] for m in models)
    body = {"kind": "structure", "name": "À nous", "prompt": "Je veux suivre [quoi]."}
    id = smart.admin("POST", "/prompt-models", body)["id"]
    smart.admin("PUT", f"/prompt-models/{id}", body | {"name": "Le nôtre"})
    assert smart.admin("GET", "/structures/builder")["models"][0]["name"] == "Le nôtre"
    smart.admin("PUT", f"/prompt-models/{models[0]['id']}", body, 404)  # those of CNG stay as they are
    smart.admin("DELETE", f"/prompt-models/{models[0]['id']}", status=404)
    smart.ana("POST", "/prompt-models", body, 403)
    smart.admin("DELETE", f"/prompt-models/{id}", status=204)


@pytest.fixture
def agents(ai):  # noqa: F811
    ai.model(ai.provider())
    execute("update ai.agents set is_active = true where code in ('smart_workflow', 'smart_structure')")
    ai.smart = {k: v["id"] for k, v in ai.admin("GET", "/structures/builder")["agents"].items()}
    yield ai
    execute("update ai.agents set is_active = false where code in ('smart_workflow', 'smart_structure')")


def approve(ai, run):  # noqa: F811
    proposal, = run["proposals"]
    return ai.admin("POST", f"/ai/proposals/{proposal['id']}/decision", {"approved": True}, 200)


def test_a_structure_from_a_prompt(agents):
    wanted = {"name": "Demande de matériel", "fields": FIELDS, "amount_field": "price", "circuit": {"minimum": 500, "steps": [{"name": "Direction", "kind": "role", "role_id": role("tenant_admin")}]}}
    run = agents.ask(agents.smart["structure"], [("read_company_setup", {})], [("propose_structure", wanted)], "C'est prêt.")
    assert "Administrateur" in str(agents.server.seen[1][2])
    summary = run["proposals"][0]["summary"]
    assert summary.startswith("Créer l'objet « Demande de matériel »") and "- Urgence : choix (Normale, Haute)" in summary and "si « Prix » atteint 500 :\n1. Direction : le rôle Administrateur" in summary
    assert agents.admin("GET", "/structures") == []  # nothing before the approval
    assert approve(agents, run) == {"status": "done", "message": None}
    id = agents.admin("GET", "/structures")[0]["id"]
    agents.ana("POST", f"/structures/{id}/records", {"entity_id": first_entity(agents.tenant), "data": {"item": "Serveur", "price": 800}})
    assert len(waiting(agents.admin)) == 1
    # A change shows what disappears.
    run = agents.ask(agents.smart["structure"], [("propose_structure", {"name": "Demande", "fields": FIELDS[:2], "replaces_id": id})], "Voilà.")
    assert "renommé « Demande »" in run["proposals"][0]["summary"] and "retirés de l'écran : Urgence" in run["proposals"][0]["summary"]
    approve(agents, run)
    assert [s["name"] for s in agents.admin("GET", "/structures")] == ["Demande"]


def test_a_circuit_from_a_prompt(agents):
    steps = [{"name": "Responsable", "kind": "manager"}, {"name": "Direction", "kind": "person", "user_id": agents.admin.user}]
    circuit = {"name": "Gros achats", "subject": "purchase_order", "minimum": 5000, "steps": steps}
    unknown = circuit | {"steps": [{"name": "DAF", "kind": "role", "role_id": agents.admin.user}]}
    run = agents.ask(agents.smart["workflow"], [("propose_circuit", unknown)], [("propose_circuit", circuit)], "C'est prêt.")
    assert "read_company_setup" in str(agents.server.seen[1][2]["messages"][-1])  # told why, the agent corrects itself
    assert "Seuil : à partir de 5 000 € HT\nÉtapes :\n1. Responsable : le responsable direct\n2. Direction : " in run["proposals"][0]["summary"]
    approve(agents, run)
    found, = agents.admin("GET", "/approvals/circuits")["circuits"]
    assert (found["name"], found["minimum"], len(found["steps"])) == ("Gros achats", 5000, 2)
    run = agents.ask(agents.smart["workflow"], [("propose_circuit", circuit | {"minimum": 100, "circuit_id": found["id"]})], "Voilà.")
    approve(agents, run)
    assert [c["minimum"] for c in agents.admin("GET", "/approvals/circuits")["circuits"]] == [100]


def test_an_employee_cannot_build_through_the_agent(agents):
    run = agents.ask(agents.smart["structure"], [("read_company_setup", {})], [("propose_structure", {"name": "Pirate", "fields": FIELDS})], "Je n'ai pas accès.", api=agents.ana)
    assert run["proposals"] == [] and [s["ok"] for s in run["steps"] if s["kind"] == "tool"] == [False, False]
