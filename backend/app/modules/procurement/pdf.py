"""PDF of a purchase order, for the supplier."""
from reportlab.lib.units import mm
from reportlab.platypus import KeepTogether, Spacer

from ..billing.pdf import RIGHT, SMALL, block, build_pdf, day, heading, lines_table, money, number, party, rate, totals_table


def render_order(order: dict) -> bytes:
    title, buyer = f'Bon de commande {order["number"]}', order["buyer"]
    dates = [f'Date : {day(order["order_date"])}', f'Livraison souhaitée : {day(order["expected_date"])}' if order["expected_date"] else ""]
    head = heading(title, dates, [block("ACHETEUR", style=SMALL), block(*party(buyer))], [block("FOURNISSEUR", style=SMALL), block(*party(order["supplier"]))])
    rows = [[block(h, style=SMALL) for h in ("Référence", "Désignation", "Quantité", "Prix unit. HT", "TVA", "Total HT")]]
    for line in order["lines"]:
        rows.append([block(line["sku"] or ""), block(line["description"]), block(f'{number(line["quantity"], 3)} {line["unit"]}', style=RIGHT),
                     block(money(line["unit_price"]), style=RIGHT), block(rate(line["vat_rate"]), style=RIGHT), block(money(line["total_ht"]), style=RIGHT)])
    totals = [["Total HT", money(order["total_ht"])], ["TVA", money(order["total"] - order["total_ht"])], ["Total TTC", money(order["total"])]]
    story = [head, Spacer(1, 9 * mm), lines_table(rows, [24, 58, 27, 26, 14, 25]), Spacer(1, 5 * mm), KeepTogether([totals_table(totals)])]
    if order["notes"]:
        story += [Spacer(1, 6 * mm), block(order["notes"])]
    story += [Spacer(1, 8 * mm), block(f'Merci de rappeler le numéro {order["number"]} sur votre bon de livraison et votre facture.', style=SMALL)]
    return build_pdf(title, buyer, story)
