"""Small French business documents, close to each other on purpose, and questions whose right document is known.

Many questions use other words than the document; some have no answer at all.
"""


def lease(who, place, rent, years, notice):
    return f"""BAIL COMMERCIAL
Entre {who}, bailleur, et la société Exemple, preneur.
Article 1 - Objet
Le bailleur donne en location au preneur les locaux situés {place}, à usage de bureaux.
Article 2 - Loyer
Le loyer annuel est fixé à {rent} euros hors taxes et hors charges. Il se règle par trimestre et d'avance.
Il est révisé chaque année selon l'indice des loyers commerciaux.
Article 3 - Travaux
Le bailleur conserve à sa charge les grosses réparations. Le preneur assure l'entretien courant des lieux.
\fArticle 4 - Durée
Le bail est consenti pour {years} années entières et consécutives.
Article 5 - Congé
Chaque partie peut y mettre fin par acte extrajudiciaire au moins {notice} mois avant l'échéance."""


def invoice(number, supplier, what, total):
    return f"FACTURE {number}\n{supplier}\nDésignation | Montant\n{what}\nTotal TTC : {total} €\nRèglement à trente jours. Pénalités de retard : trois fois le taux d'intérêt légal."


DOCUMENTS = {
    "Bail Lyon": lease("la SCI des Quais", "12 quai Perrache à Lyon", "14 400", "neuf", "six"),
    "Bail Nantes": lease("Madame Le Goff", "3 rue Crébillon à Nantes", "9 600", "trois", "trois"),
    "Assurance bureaux": "CONTRAT D'ASSURANCE MULTIRISQUE\n1. Garanties\nSont couverts l'incendie, le vol et le dégât des eaux dans les locaux professionnels.\n2. Franchise\nUne somme de 350 euros reste à la charge de l'assuré pour chaque sinistre.\n3. Déclaration\nTout sinistre se déclare dans les cinq jours ouvrés, deux jours en cas de vol.",
    "Assurance véhicules": "CONTRAT FLOTTE AUTOMOBILE\n1. Véhicules garantis\nLes camionnettes et voitures de service de la société.\n2. Franchise\nBris de glace : 80 euros. Accident responsable : 600 euros.\n3. Assistance\nDépannage et remorquage jour et nuit, sans limite de distance.",
    "Règlement intérieur": "RÈGLEMENT INTÉRIEUR\nArticle 1 - Horaires\nLes bureaux ouvrent de 8 h à 19 h. La présence est attendue entre 10 h et 16 h.\nArticle 2 - Sécurité\nIl est interdit de fumer ou de vapoter dans les locaux. Le port du casque est obligatoire à l'entrepôt.\nArticle 3 - Sanctions\nTout manquement peut donner lieu à un avertissement, une mise à pied ou un licenciement.",
    "Charte télétravail": "CHARTE DU TÉLÉTRAVAIL\n1. Principe\nChaque salarié peut travailler depuis son domicile deux jours par semaine, avec l'accord de son responsable.\n2. Matériel\nLa société fournit un ordinateur portable et un écran.\n3. Indemnité\nUne allocation forfaitaire de 2,70 euros est versée pour chaque journée passée à la maison.",
    "Politique de voyages": "POLITIQUE DE DÉPLACEMENTS\n1. Train\nLe train est préféré pour tout trajet de moins de quatre heures, en seconde classe.\n2. Hôtel\nLa nuitée est remboursée jusqu'à 130 euros à Paris et 95 euros ailleurs.\n3. Repas\nLes repas du soir sont pris en charge à hauteur de 25 euros, sur présentation d'un justificatif.",
    "Contrat maintenance informatique": "CONTRAT D'INFOGÉRANCE\nArticle 1 - Prestations\nLe prestataire surveille les serveurs, applique les correctifs et sauvegarde les données chaque nuit.\nArticle 2 - Délais d'intervention\nPanne bloquante : prise en charge en une heure. Autre incident : le jour ouvré suivant.\nArticle 3 - Prix\nLe forfait mensuel est de 890 euros hors taxes.\nArticle 4 - Résiliation\nLe contrat se renouvelle tacitement, sauf lettre recommandée adressée deux mois avant son terme.",
    "Contrat nettoyage": "CONTRAT D'ENTRETIEN DES LOCAUX\nArticle 1 - Prestations\nPassage trois fois par semaine : sols, sanitaires, corbeilles. Vitres une fois par trimestre.\nArticle 2 - Prix\nLe forfait mensuel est de 420 euros hors taxes.\nArticle 3 - Résiliation\nLe contrat peut être arrêté à tout moment avec un préavis d'un mois.",
    "CGV": "CONDITIONS GÉNÉRALES DE VENTE\nArticle 1 - Commandes\nToute commande est ferme après signature du devis et versement d'un acompte de 30 %.\nArticle 2 - Livraison\nLes délais sont indicatifs. Le transfert des risques a lieu à la remise au transporteur.\nArticle 3 - Garantie\nLes produits sont garantis deux ans contre tout défaut de fabrication.\nArticle 4 - Retours\nUn article non utilisé est repris dans les quatorze jours. Les frais de renvoi restent dus par le client.\nArticle 5 - Litiges\nLe tribunal de commerce de Lyon est seul compétent.",
    "Accord de confidentialité Borel": "ACCORD DE CONFIDENTIALITÉ\nEntre la société Exemple et la société Borel Industrie.\nArticle 1 - Informations protégées\nPlans, prix, listes de clients et procédés de fabrication.\nArticle 2 - Durée\nLe secret est gardé pendant cinq ans après la fin des échanges.\nArticle 3 - Manquement\nToute divulgation donne lieu à une indemnité de 50 000 euros.",
    "Statuts": "STATUTS DE LA SOCIÉTÉ EXEMPLE\nArticle 1 - Forme\nSociété par actions simplifiée au capital de 60 000 euros.\nArticle 2 - Président\nLe président est nommé pour quatre ans par les associés.\nArticle 3 - Cession d'actions\nToute vente d'actions à un tiers est soumise à l'agrément des associés.\nArticle 4 - Exercice\nL'exercice social commence le 1er avril et se termine le 31 mars.",
    "PV assemblée 2026": "PROCÈS-VERBAL DE L'ASSEMBLÉE GÉNÉRALE DU 18 SEPTEMBRE 2026\nPremière résolution : les comptes sont approuvés et font apparaître un bénéfice de 82 300 euros.\nDeuxième résolution : un dividende de 1,20 euro par action est distribué.\nTroisième résolution : le mandat du commissaire aux comptes est renouvelé.",
    "Prêt bancaire": "CONTRAT DE PRÊT PROFESSIONNEL\n1. Montant\nLa banque prête 120 000 euros pour l'achat de machines.\n2. Remboursement\nSoixante mensualités de 2 154 euros, au taux fixe de 2,9 %.\n3. Remboursement anticipé\nPossible à tout moment, avec des frais de 3 % du capital restant dû.\n4. Sûreté\nNantissement du matériel financé.",
    "Notice presse hydraulique": "PRESSE HYDRAULIQUE PH-40 - NOTICE\n1. Mise en service\nVérifier le niveau d'huile puis purger le circuit.\n2. Entretien\nVidange toutes les 500 heures avec une huile ISO 46. Remplacer le filtre à chaque vidange.\n3. Pannes\nCode E07 : pression insuffisante, contrôler la pompe. Code E12 : capteur de porte ouvert.",
    "Notice chariot élévateur": "CHARIOT ÉLÉVATEUR CE-15 - NOTICE\n1. Charge\nNe jamais lever plus de 1 500 kg.\n2. Batterie\nRecharger huit heures, dans un endroit aéré.\n3. Pannes\nCode E07 : batterie faible. Code E21 : frein de stationnement serré.",
    "Compte rendu chantier Mercier": "COMPTE RENDU DE CHANTIER - CLIENT MERCIER\nRéunion du 4 novembre 2026.\nLa dalle est coulée. La pose des cloisons prend dix jours de retard à cause d'une rupture de stock chez le fournisseur.\nLe client demande une prise supplémentaire dans la cuisine.\nProchaine réunion le 18 novembre.",
    "Audit énergétique": "AUDIT ÉNERGÉTIQUE DE L'ENTREPÔT\nLa toiture laisse fuir la moitié de la chaleur. L'isoler coûterait 38 000 euros et ferait économiser 6 200 euros par an.\nLes éclairages anciens peuvent être remplacés par des LED, amorties en deux ans.",
    "Plan de formation": "PLAN DE FORMATION 2027\nSecourisme : douze personnes en février. Anglais commercial : quatre vendeurs, trente heures chacun.\nHabilitation électrique : deux techniciens, à renouveler tous les trois ans.\nBudget total : 18 500 euros.",
    "Registre RGPD": "REGISTRE DES TRAITEMENTS\nClients : nom, adresse, courriel. Gardés trois ans après le dernier contact.\nCandidats : curriculum vitae détruit au bout de deux ans.\nVidéosurveillance : images effacées après trente jours.\nLe délégué à la protection des données répond aux demandes d'accès sous un mois.",
    **{f"Facture FA-2026-{n:04}": invoice(f"FA-2026-{n:04}", s, w, t) for n, s, w, t in (
        (112, "Papeterie Centrale", "Ramettes A4 | 84,00", "100,80"), (113, "Papeterie Centrale", "Cartouches d'encre | 210,00", "252,00"), (121, "Électricité Roux", "Remplacement du tableau électrique | 1 850,00", "2 220,00"),
        (131, "Garage du Parc", "Révision camionnette AB-123-CD | 390,00", "468,00"), (132, "Garage du Parc", "Pneus camionnette EF-456-GH | 520,00", "624,00"))},
}

QUESTIONS = [
    # The words of the document
    ("loyer annuel du local de Lyon", "Bail Lyon"), ("montant du loyer à Nantes", "Bail Nantes"), ("franchise dégât des eaux", "Assurance bureaux"), ("franchise bris de glace", "Assurance véhicules"),
    ("dividende par action", "PV assemblée 2026"), ("délai d'intervention panne bloquante", "Contrat maintenance informatique"), ("habilitation electrique a renouveler", "Plan de formation"),
    # Exact references
    ("FA-2026-0113", "Facture FA-2026-0113"), ("facture FA-2026-0121", "Facture FA-2026-0121"), ("AB-123-CD", "Facture FA-2026-0131"), ("code E12", "Notice presse hydraulique"), ("E21", "Notice chariot élévateur"),
    ("accord avec Borel", "Accord de confidentialité Borel"), ("chantier Mercier", "Compte rendu chantier Mercier"),
    # Other words
    ("Puis-je bosser de chez moi le vendredi ?", "Charte télétravail"), ("Combien touche-t-on par jour de travail à la maison ?", "Charte télétravail"), ("Quel est le plafond pour une chambre à Paris ?", "Politique de voyages"),
    ("Faut-il prendre l'avion ou le rail ?", "Politique de voyages"), ("Que se passe-t-il si je dévoile un secret de fabrication ?", "Accord de confidentialité Borel"), ("Peut-on solder l'emprunt plus tôt ?", "Prêt bancaire"),
    ("À quelle date clôture-t-on les comptes ?", "Statuts"), ("Qui doit donner son accord si un associé vend ses parts ?", "Statuts"), ("Pourquoi les travaux chez le client ont-ils pris du retard ?", "Compte rendu chantier Mercier"),
    ("Comment réduire notre facture de chauffage ?", "Audit énergétique"), ("Combien de temps garde-t-on un CV ?", "Registre RGPD"), ("Combien de temps garde-t-on les enregistrements des caméras ?", "Registre RGPD"),
    ("Quel poids maximum peut porter l'engin ?", "Notice chariot élévateur"), ("Quand changer l'huile de la machine ?", "Notice presse hydraulique"), ("Un client peut-il renvoyer un produit ?", "CGV"),
    ("Quelle avance demander à la commande ?", "CGV"), ("Comment arrêter le contrat de ménage ?", "Contrat nettoyage"), ("Combien coûte la femme de ménage chaque mois ?", "Contrat nettoyage"),
    ("Qui s'occupe des sauvegardes de nos serveurs ?", "Contrat maintenance informatique"), ("On nous a cambriolés, sous quel délai prévenir l'assureur ?", "Assurance bureaux"), ("Ma voiture de service est en panne sur l'autoroute", "Assurance véhicules"),
    ("A-t-on le droit de fumer une cigarette électronique au bureau ?", "Règlement intérieur"), ("Combien a-t-on gagné cette année ?", "PV assemblée 2026"), ("Combien ont coûté les pneus ?", "Facture FA-2026-0132"),
    ("Combien a-t-on payé l'électricien ?", "Facture FA-2026-0121"), ("Quels cours sont prévus pour les commerciaux ?", "Plan de formation"),
    # Nothing answers
    ("Quelle est la recette du gâteau au chocolat ?", None), ("Qui a gagné la coupe du monde de football ?", None), ("FA-2026-0999", None), ("Quel temps fera-t-il demain à Marseille ?", None),
    ("Quelle est la taille de la tour Eiffel ?", None), ("Comment soigner un rhume ?", None),
]
