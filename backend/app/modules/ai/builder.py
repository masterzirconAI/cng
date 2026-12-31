"""Smart Workflow and Smart Structure: an agent reads how the company is organised, then proposes a circuit or a structure.

What is proposed is described in full, from the identifiers it will really use, because that is all the person sees before approving.
"""
from uuid import UUID

from pydantic import Field

from ...tenants import call
from ..workflow.router import Circuit, Step
from ..workflow.structures import RecordCircuit, Structure
from ..workflow.structures import save as save_structure

SUBJECTS = {"purchase_order": "commandes fournisseurs", "supplier_invoice": "factures fournisseurs", "expense": "notes de frais", "leave": "congés"}
KINDS = {"text": "texte", "long_text": "texte long", "number": "nombre", "amount": "montant en euros", "date": "date", "boolean": "oui ou non", "choice": "choix", "email": "e-mail",
         "person": "personne de l'entreprise", "link": "lien"}
# The names shown on the screens for the roles of CNG.
ROLES = {"tenant_admin": "Administrateur", "manager": "Responsable", "accountant": "Comptable", "hr_manager": "Ressources humaines", "employee": "Salarié", "tenant_user": "Utilisateur",
         "finance_manager": "Direction financière", "procurement_manager": "Responsable achats", "hr_user": "Consultation RH", "ai_governance_admin": "Gouvernance IA"}


class Refused(Exception):
    """Told to the model, which can correct its proposal."""


class CircuitProposal(Circuit):
    circuit_id: UUID | None = Field(None, description="The circuit to replace. Empty: a new one")


class StructureProposal(Structure):
    replaces_id: UUID | None = Field(None, description="The structure to change, given with all its fields. Empty: a new one")
    circuit: RecordCircuit | None = Field(None, description="Approval of each record, created with a new structure")


def company_setup(c, given=None) -> dict:
    """Needs the right to manage circuits: the database checks it."""
    found = call(c.sb, "workflow", "list_circuits", c.tenant_id, c.user)
    built = call(c.sb, "workflow", "builder", c.tenant_id, c.user)
    return {"roles": [{"id": r["id"], "name": ROLES.get(r["code"], r["name"])} for r in found["roles"]], "people": found["people"], "entities": found["entities"],
            "circuits": [{k: v for k, v in x.items() if k != "pending"} for x in found["circuits"]],
            "structures": [{k: v for k, v in s.items() if k not in ("records", "circuits")} for s in built["structures"]]}


def name_of(rows: list[dict], id, what: str, key: str = "name") -> str:
    row = next((r for r in rows if r["id"] == str(id)), None)
    if not row:
        raise Refused(f"{what} inconnu(e) : {id}. Utilise un identifiant donné par read_company_setup.")
    return row[key]


def number(value) -> str:
    return f"{value:,.2f}".replace(",", " ").replace(".", ",").removesuffix(",00")


def describe_steps(setup: dict, steps: list[Step]) -> list[str]:
    who = {"manager": lambda s: "le responsable direct", "role": lambda s: f"le rôle {name_of(setup['roles'], s.role_id, 'Rôle')}", "person": lambda s: name_of(setup["people"], s.user_id, "Personne", "email")}
    return [f"{i}. {s.name} : {who[s.kind](s)}" for i, s in enumerate(steps, 1)]


def describe_circuit(c, given: CircuitProposal) -> str:
    setup = company_setup(c)
    before = name_of(setup["circuits"], given.circuit_id, "Circuit") if given.circuit_id else None
    if given.structure_id:
        name_of(setup["structures"], given.structure_id, "Objet")
        structure = next(s for s in setup["structures"] if s["id"] == str(given.structure_id))
        if given.minimum and not structure["amount_field"]:
            raise Refused("Cet objet n'a pas de montant à comparer : laisse le seuil à 0.")
    subject = f"fiches « {structure['name']} »" if given.structure_id else SUBJECTS[given.subject]
    unit = "jour(s)" if given.subject == "leave" else "" if given.structure_id else "€" if given.subject == "expense" else "€ HT"
    return "\n".join([
        f"Remplacer le circuit « {before} » par « {given.name} »" if before else f"Créer le circuit « {given.name} »",
        f"Pour : {subject}", f"Société : {name_of(setup['entities'], given.entity_id, 'Société') if given.entity_id else 'toutes'}",
        f"Seuil : à partir de {number(given.minimum)} {unit}".rstrip() if given.minimum else "Seuil : toujours",
        "Étapes :", *describe_steps(setup, given.steps), "Actif dès votre accord" if given.is_active else "Enregistré sans être utilisé"])


def save_circuit(c, given: CircuitProposal) -> None:
    data = given.model_dump(mode="json")
    call(c.sb, "workflow", "save_circuit", c.tenant_id, c.user, id=data.pop("circuit_id"), entity=data.pop("entity_id"), structure=data.pop("structure_id"), **data)


def describe_structure(c, given: StructureProposal) -> str:
    setup = company_setup(c)
    before = None
    if given.replaces_id:
        name_of(setup["structures"], given.replaces_id, "Objet")
        before = next(s for s in setup["structures"] if s["id"] == str(given.replaces_id))
        if given.circuit:
            raise Refused("Pour un objet qui existe déjà, le circuit se prépare avec Smart Workflow.")
    if any(s["name"].lower() == given.name.lower() and s is not before for s in setup["structures"]):
        raise Refused(f"Un objet s'appelle déjà « {given.name} » : modifie-le avec replaces_id ou choisis un autre nom.")
    if given.circuit and given.circuit.minimum and not given.amount_field:
        raise Refused("Un seuil demande amount_field.")

    def field(f) -> str:
        more = f" ({', '.join(f.options)})" if f.options else f" vers « {name_of(setup['structures'], f.structure_id, 'Objet')} »" if f.structure_id else ""
        return f"- {f.label} : {KINDS[f.kind]}{more}{', obligatoire' if f.required else ''}"

    roles = lambda ids: ", ".join(name_of(setup["roles"], r, "Rôle") for r in ids)  # noqa: E731
    lines = [f"Modifier l'objet « {before['name']} »" + (f", renommé « {given.name} »" if before["name"] != given.name else "") if before else f"Créer l'objet « {given.name} »"]
    lines += [given.description] if given.description else []
    lines += ["Champs :", *map(field, given.fields)]
    if before and (gone := [f["label"] for f in before["fields"] if f["code"] not in {x.code for x in given.fields}]):
        lines.append(f"Champs retirés de l'écran : {', '.join(gone)}")
    lines.append(f"Peuvent ajouter une fiche : {roles(given.write_roles) if given.write_roles else 'tous les membres'}")
    lines.append("Voient toutes les fiches : " + {"author": "les gestionnaires des workflows. Chacun voit les siennes", "everyone": "tous les membres", "roles": roles(given.read_roles)}[given.read_access])
    if given.circuit:
        label = next((f.label for f in given.fields if f.code == given.amount_field), "")
        lines += [f"Validation {f'si « {label} » atteint {number(given.circuit.minimum)}' if given.circuit.minimum else 'de chaque fiche'} :", *describe_steps(setup, given.circuit.steps)]
    if not given.is_active:
        lines.append("Enregistré sans être utilisé")
    return "\n".join(lines)


def create_structure(c, given: StructureProposal) -> None:
    structure = Structure.model_validate(given.model_dump(exclude={"replaces_id", "circuit"}))
    save_structure(c.sb, c.tenant_id, c.user, given.replaces_id, structure, given.circuit)
