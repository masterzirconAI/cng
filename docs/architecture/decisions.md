# Décisions d'architecture

1. **Un backend modulaire.** Une application FastAPI avec des modules, au lieu de cinq microservices. Un module ne sera séparé que si un besoin réel apparaît.
2. **Une application React.** Les rôles décident de ce qui est affiché. Le backend et la base décident de ce qui est autorisé.
3. **Multi-entreprise.** Une base Supabase, un `tenant_id` sur chaque table métier, et la RLS. Un utilisateur peut appartenir à plusieurs entreprises.
4. **Écritures par le backend.** Le navigateur n'a aucun droit d'écriture sur la base.
5. **Journal d'audit en ajout seul.** Même le backend ne peut ni modifier ni supprimer un événement.
6. **Secrets.** La clé `service_role` reste dans l'environnement du backend, jamais dans le navigateur ni dans Git.
7. **Règles de facturation dans la base.** Numérotation sans trou, documents émis figés, plafond des avoirs et des paiements sont garantis par PostgreSQL, y compris en cas d'accès simultanés.
8. **Copies figées.** Une facture émise garde sa propre copie des informations du vendeur et du client. Le PDF est produit uniquement à partir d'elle.
9. **Base existante conservée.** Les six premières migrations sont la copie exacte de celles du projet Supabase « Confluence NEWAI Governance ». Les suivantes s'y ajoutent.
10. **Une seule facturation.** Elle vit dans `billing`. Les tables vides `finance.customers`, `finance.invoices`, `finance.invoice_lines` et `finance.payments` sont fermées au navigateur, car elles permettaient de modifier une facture émise.
11. **Un module à la fois.** Un schéma (`hr`, `inventory`, etc.) n'est exposé par l'API qu'une fois ses droits revus et testés.
12. **L'offre est appliquée côté serveur.** Chaque module déclare la fonction de l'offre dont il dépend (`require(..., feature=...)` dans l'API, `private.tenant_has_feature` dans la base). Sans elle, les données restent lisibles mais ne changent plus.
13. **Plusieurs sociétés par entreprise.** Une entreprise cliente (`platform.tenants`) contient une ou plusieurs sociétés (`core.entities`). Paramètres de facturation, numérotation et documents appartiennent à une société. Les clients et les produits sont communs. La facturation n'accepte que les sociétés en euros.
14. **Des permissions, pas des rôles.** Le code vérifie une permission de `iam.permissions` avec `private.has_permission(entreprise, utilisateur, permission, société)`. Un membre a plusieurs rôles (`iam.member_roles`), chacun pour toute l'entreprise ou pour une société. Une entreprise peut créer ses propres rôles.
15. **Personne ne donne plus de droits qu'il n'en a.** La règle vaut pour les invitations, les changements de rôle et les rôles personnalisés. Personne ne modifie son propre accès.
16. **Contrat d'API tiré du code.** La page `/about-api` lit le contrat OpenAPI de l'API en marche. Chaque point d'accès y déclare la permission et le module qu'il exige. Chaque appel a un identifiant (`X-Request-ID`), repris dans les erreurs, les journaux et l'audit.
17. **Un seul service de documents.** Les autres modules désignent un document par son identifiant et ne connaissent jamais son emplacement. Un fichier est écrit une fois, sous `entreprise/société/module/document/version`. Une nouvelle version crée un nouveau fichier.
18. **Les droits d'un document sont ceux de son module.** Un contrat de travail exige `hr.contract.read`, pas `documents.read`. Les fichiers passent toujours par l'API, qui vérifie les droits et l'empreinte à chaque lecture.
19. **Personne ne valide sa propre demande.** Un congé, une feuille de temps ou une dépense est validé par un responsable hiérarchique, ou par une personne qui a le droit dans la société du salarié. Seule exception : un administrateur de l'entreprise qui n'a pas de responsable.
20. **Un justificatif est un document financier confidentiel.** Il est conservé par le service de documents. Le salarié et ceux qui valident y accèdent par la dépense, sans droit sur les autres documents financiers.
21. **L'auteur d'un achat ne le valide pas.** Cela vaut pour les commandes et les factures fournisseurs. Exception : l'administrateur de l'entreprise, pour qu'une entreprise d'une seule personne puisse travailler.
22. **Le stock ne change que par un mouvement.** Un mouvement ne se modifie pas : on le corrige par un autre. Le stock est valorisé au coût moyen pondéré. Un transfert entre deux sociétés est refusé, car c'est une vente.
23. **La comptabilité lit les autres modules, qui ne la connaissent pas.** Elle crée un brouillon par opération (facture, règlement, achat, frais). Le comptable le relit, puis le valide. Une même opération n'est jamais reprise deux fois.
24. **Une écriture validée ne change plus.** Son numéro suit l'ordre des validations dans l'exercice, sans trou. Des déclencheurs de la base bloquent toute modification, même hors de l'application.
25. **Un seul fichier client.** Le CRM et les projets utilisent les clients de la facturation. L'ancienne table `finance.customers` ne sert plus. Convertir un prospect crée la fiche client ou rejoint une fiche existante.
26. **Être dans l'équipe suffit pour voir un projet.** Un salarié n'a besoin d'aucun droit particulier. Seul un projet en cours accepte des heures, et elles comptent une fois la feuille de temps validée.
27. **Les documents sont lus sur nos serveurs.** Tesseract lit les scans, sans service extérieur ni coût par page. Un fournisseur comme Azure pourra s'ajouter, avec l'accord de l'entreprise, car ses documents sortiraient de CNG.
28. **Une lecture propose, une personne décide.** Les champs lus portent une note de confiance. Ils remplissent un formulaire, mais rien n'est enregistré en facture ou en comptabilité sans validation. Une correction garde la valeur lue à côté.
29. **Une clé d'API est un compte technique.** Elle s'échange contre un jeton d'une heure, puis suit les mêmes contrôles qu'une personne, y compris l'isolation des données. Supabase garde seulement l'empreinte du secret. Une clé expire au bout d'un an au plus et ne peut pas gérer les accès.
30. **La consommation est comptée en mémoire, puis enregistrée toutes les 30 secondes.** Elle sert à surveiller, pas à facturer : un arrêt brutal peut faire perdre les 30 dernières secondes. Elle ne contient ni identifiant de document ni contenu.
31. **Un responsable ne voit ni le contrat ni le salaire de son équipe.** Seuls les RH et le salarié les voient. Les montants ne vont pas dans le journal d'audit, que d'autres personnes lisent.
32. **Les notifications naissent dans la base, avec le changement lui-même.** Une demande faite par l'écran, par l'API ou par une clé prévient toujours la bonne personne : le responsable direct, ou ceux qui ont le droit de valider.
33. **L'e-mail complète l'application.** Il part après cinq minutes, seulement pour ce qui n'est pas lu, en un seul message. Il ne contient aucun montant de salaire. Sans serveur SMTP configuré, rien ne part.
34. **CNG prépare la paie, il ne la calcule pas.** Les cotisations changent souvent et une erreur engage l'employeur. CNG rassemble les éléments, les fait valider, les exporte, puis remet les bulletins produits par le logiciel de paie.
