# Liste de contrôle fonctionnelle

État au 1er janvier 2027, branche `dev`. La référence est le CNG Master Prompt V5.

Statuts : `VERIFIED_OPERATIONAL`, `IMPLEMENTED_NEEDS_TESTING`, `PARTIALLY_IMPLEMENTED`, `MOCKED_OR_SIMULATED`, `NOT_IMPLEMENTED`, `BLOCKED_BY_DEPENDENCY`, `BLOCKED_BY_ACCESS`.

« Vérifié » veut dire testé avec un Supabase local (PostgreSQL 17, Auth et API réels), pas sur la base en ligne. Les migrations `20261230200000`, `20261230200050`, `20261230200100`, `20261230210000`, `20261230220000`, `20261230230000`, `20261230240000`, `20261230250000`, `20261230260000`, `20261230270000`, `20261230280000`, `20261230290000`, `20261230300000`, `20261230310000`, `20261230320000`, `20261230330000`, `20261230340000`, `20261230350000`, `20261230360000`, `20261231000000`, `20261231010000`, `20261231020000`, `20261231030000`, `20261231040000`, `20261231050000`, `20261231060000`, `20261231070000` et `20261231080000`, `20261231090000`, `20261231100000`, `20261231200000`, `20261231300000`, `20261231400000`, `20270101100000`, `20270101110000`, `20270101120000`, `20270101130000`, `20270101140000` ne sont pas installées en ligne.

## Synthèse

| Module | Offre requise | Statut |
|---|---|---|
| Connexion et comptes | toutes | PARTIALLY_IMPLEMENTED |
| Entreprises et offres | opérateur CNG | PARTIALLY_IMPLEMENTED |
| Sociétés (entités juridiques) | toutes | VERIFIED_OPERATIONAL |
| Membres et rôles | toutes | VERIFIED_OPERATIONAL |
| Journal d'audit | toutes | VERIFIED_OPERATIONAL |
| Facturation | `finance` | PARTIALLY_IMPLEMENTED |
| Notes de frais | `finance` | PARTIALLY_IMPLEMENTED |
| Comptabilité | `finance` | PARTIALLY_IMPLEMENTED |
| Organisation (services, centres de coût) | `hr` | PARTIALLY_IMPLEMENTED (services seulement) |
| Salariés et congés | `hr` | PARTIALLY_IMPLEMENTED |
| Contrats de travail et salaires | `hr` | PARTIALLY_IMPLEMENTED |
| Temps | `time_tracking` | PARTIALLY_IMPLEMENTED |
| Préparation de la paie et bulletins | `payroll` | PARTIALLY_IMPLEMENTED |
| Achats | `procurement` | PARTIALLY_IMPLEMENTED |
| Stock | `inventory` | PARTIALLY_IMPLEMENTED |
| CRM | `crm` | PARTIALLY_IMPLEMENTED |
| Projets | `projects` | PARTIALLY_IMPLEMENTED |
| Rapports | celle du module lu | PARTIALLY_IMPLEMENTED |
| Documents | `documents` | PARTIALLY_IMPLEMENTED |
| OCR et recherche | `documents` | PARTIALLY_IMPLEMENTED |
| Circuits de validation | `workflows` | PARTIALLY_IMPLEMENTED |
| Smart Workflow et Smart Structure | `workflows`, et `ai` pour les prompts | IMPLEMENTED_NEEDS_TESTING |
| Agents IA | `ai` | PARTIALLY_IMPLEMENTED, jamais essayé avec un vrai fournisseur (aucune clé) |
| Notifications | toutes | PARTIALLY_IMPLEMENTED |

Seule l'offre ENTERPRISE comprend aujourd'hui la paie, le stock, le CRM et les projets. L'offre STARTER ne comprend pas la facturation. L'offre STARTER active `ai_basic`, un code qui n'est relié à aucune fonction.

## Connexion et comptes

- Fichiers : `backend/app/auth.py`, `backend/app/modules/accounts/`, `frontend/src/pages/Auth.tsx`
- Base : `auth.users`, `iam.profiles`. API : `GET /api/v1/me`
- Droits : session Supabase valide, vérifiée à chaque appel

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Connexion par e-mail et mot de passe | Écran et session réels | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Invitation, puis choix du mot de passe | E-mail Supabase et écran dédié | Modèle d'e-mail en français | Navigateur avec un vrai e-mail local : réussi | VERIFIED_OPERATIONAL |
| Mot de passe oublié | Lien par e-mail, puis choix d'un nouveau mot de passe | | Navigateur avec un vrai e-mail local : réussi | VERIFIED_OPERATIONAL |
| Changement du mot de passe | Page « Mon compte », avec le mot de passe actuel | | Navigateur : réussi | VERIFIED_OPERATIONAL |
| Profil (nom, téléphone) | Page « Mon compte ». Le nom s'affiche dans le menu et dans la page Équipe | Autres langues que le français | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Double authentification | Code d'une application du téléphone. Chacun peut l'activer. Le Pilote peut l'imposer à son équipe, chaque entreprise à ses membres. L'API et la base refusent une session sans code | Codes de secours, passkeys | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Téléphone perdu | Le Pilote retire la protection d'un compte, avec une trace dans le journal | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Connexion par Google, Microsoft ou SSO | | Tout, et des accès chez le fournisseur | Aucun | BLOCKED_BY_ACCESS |

## Import et recherche

- Fichiers : `backend/app/modules/imports/`, `backend/app/spreadsheets.py`, `frontend/src/company/Imports.tsx`, `frontend/src/shell/Search.tsx`
- Base : `core.import_file`, `core.list_file`, `core.search`. API : `/api/v1/tenants/{id}/imports`, `/api/v1/tenants/{id}/search`
- Droits : ceux du module concerné, vérifiés dans la base pour chaque ligne

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Import de fichiers Excel et CSV | Clients, produits, fournisseurs, articles en stock, salariés, prospects. Colonnes reconnues ou choisies à la main, vérification complète avant d'enregistrer, erreurs ligne par ligne, modèle à télécharger, mise à jour des fiches existantes. 2 000 lignes par fichier | Factures passées, soldes de départ en comptabilité, quantités en stock | Navigateur et API : réussi, avec des fichiers fabriqués | VERIFIED_OPERATIONAL |
| Export des fiches vers Excel, puis retour | Mêmes colonnes que l'import | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Recherche dans les données | Clients, devis, factures, fournisseurs, commandes, prospects, opportunités, projets, salariés, documents, selon les droits de chacun | Tolérance aux fautes de frappe | Navigateur et API : réussi | VERIFIED_OPERATIONAL |

## API

- Fichiers : `backend/app/http.py`, `backend/app/contract.py`, `frontend/src/pages/AboutApi.tsx`. Page : `/about-api`

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| API REST versionnée | 335 points d'accès, dont 333 sous `/api/v1` et 2 contrôles d'état | Tris et filtres, idempotence | API : réussi | PARTIALLY_IMPLEMENTED |
| Erreurs et identifiant de requête | Format unique, identifiant repris dans les journaux et l'audit | | API : réussi | VERIFIED_OPERATIONAL |
| Contrat OpenAPI | JSON, YAML, Swagger UI et ReDoc, avec la permission et le module requis | Schémas des réponses | API : réussi | PARTIALLY_IMPLEMENTED |
| Portail About API | Architecture, catalogue réel, exemples, erreurs, historique | Bac à sable intégré | Navigateur, exemple Python exécuté | PARTIALLY_IMPLEMENTED |
| Clés d'API et droits par clé | Rôles par société, date de fin, révocation immédiate, affichage unique. Une clé ne gère jamais les accès | OAuth pour des applications tierces | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Suivi de la consommation | Par entreprise, par compte et par clé, 90 jours, avec les erreurs et les durées | Alertes, coûts, facturation à l'usage | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Protection contre les abus | Limite par minute réglable par compte et par clé, limite par adresse pour les visiteurs sans compte, requêtes de 1 Mo au maximum sans fichier | Compteur commun à plusieurs programmes, limite par offre | API : réussi | PARTIALLY_IMPLEMENTED |
| Passerelle : délais, adresses IP, répartition de charge | | Tout, dépend de l'hébergement | Aucun | BLOCKED_BY_DEPENDENCY |

## Console

- Fichiers : `frontend/src/shell/` (menu et droits d'affichage dans `navigation.ts`, cadre, recherche, accueil), `frontend/src/lib/link.ts`

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Menu par métier, selon les droits et l'offre | Six rubriques, toutes les pages à deux niveaux | | Navigateur, administrateur et salarié : réussi | VERIFIED_OPERATIONAL |
| Accueil | Chiffres de l'année, notifications non lues, accès rapides, graphique | Choix des accès rapides | Navigateur : réussi | VERIFIED_OPERATIONAL |
| Recherche d'une page | Par nom ou mot proche, Ctrl K | Recherche dans les données (clients, factures) | Navigateur : réussi | PARTIALLY_IMPLEMENTED |
| Adresse par page | Retour, rechargement et liens des e-mails | Vues internes d'une page | Navigateur : réussi | VERIFIED_OPERATIONAL |
| Téléphone | Menu coulissant et barre du bas, 36 pages sans débordement | | Navigateur à 390 pixels : réussi | VERIFIED_OPERATIONAL |

## Entreprises et offres

- Fichiers : `backend/app/modules/platform/`, `backend/app/tenants.py`, `frontend/src/pages/Platform.tsx`
- Base : `platform.*`, `licensing.*`, fonctions `platform.create_tenant`, `platform.update_tenant`, `licensing.tenant_license`
- API : `/api/v1/tenants`, `/api/v1/packages`. Droits : opérateur inscrit dans `platform.pilot_operators`

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Créer une entreprise avec son offre | Fait | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Suspendre, fermer ou réactiver | Fait, coupe l'accès dans tous les modules | | API et RLS : réussi | VERIFIED_OPERATIONAL |
| Changer d'offre | Fait, refusé s'il y a trop d'utilisateurs | | API : réussi | VERIFIED_OPERATIONAL |
| Bloquer un module hors de l'offre | Fait pour la facturation, dans l'API et la base | À appliquer à chaque nouveau module | API : réussi | VERIFIED_OPERATIONAL |
| Limiter le nombre d'utilisateurs | Fait, y compris en accès simultanés | | API : réussi | VERIFIED_OPERATIONAL |
| Créer ou modifier une offre | Nom, modules, nombre d'utilisateurs, retrait de la vente | Prix, suppression | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Licences par personne | Nombre fixé par le Pilote, attribution par l'administrateur, licence rendue au départ | Autres licences que celle des documents, facturation | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Dates et paiement de l'abonnement CNG | La date de fin est respectée | Écran, prestataire de paiement | Date de fin : réussi | BLOCKED_BY_DEPENDENCY |

## Réglages

- Fichiers : `backend/app/modules/settings/`, `backend/app/platform_settings.py`, `frontend/src/lib/SettingsForm.tsx`. Base : `core.setting_*`. API : `/settings` pour le Pilote, `/tenants/{id}/settings`
- Droits : opérateur CNG, ou `tenant.manage` pour l'entreprise

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Réglages de la plateforme | Limites de l'API, taille des fichiers, serveur d'e-mails avec un essai d'envoi. Le mot de passe reste sur le serveur | Stockage, conservation des données | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Réglages de chaque entreprise | Partage, validation des commandes, justificatifs, délais des rappels, durée des clés. Sans choix, la valeur de CNG s'applique | Modèles d'e-mail, étapes de validation, étapes du CRM | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |

## Membres et rôles

- Fichiers : `backend/app/modules/members/`, `frontend/src/company/Team.tsx`
- Base : `iam.tenant_memberships`, fonctions `iam.add_member`, `iam.update_member`, `iam.list_members`
- API : `/api/v1/tenants/{id}/members`. Droits : `users.read`, `users.manage`, `roles.manage`

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Inviter une personne ou renvoyer l'invitation | Fait, un compte existant est ajouté directement | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Changer un rôle, suspendre, retirer, réactiver | Fait | | API : réussi | VERIFIED_OPERATIONAL |
| Plusieurs rôles par personne, par société ou pour toute l'entreprise | Fait | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Rôles personnalisés | Fait | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Interdire de donner plus de droits qu'on n'en a | Fait | | API : réussi | VERIFIED_OPERATIONAL |
| Garder au moins un administrateur | Personne ne peut modifier son propre accès | | API : réussi | VERIFIED_OPERATIONAL |
| Permissions fines par rôle | Catalogue `iam.permissions` (32 permissions) utilisé par l'API et la base | À appliquer à chaque nouveau module | API et RLS : réussi | VERIFIED_OPERATIONAL |

## Sociétés

- Fichiers : `backend/app/modules/entities/`, `frontend/src/company/Entities.tsx`. Base : `core.entities`. API : `/api/v1/tenants/{id}/entities`
- Droits : `entities.manage`

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Ajouter, modifier, désactiver une société | Fait, une société est créée avec l'entreprise | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Paramètres, numérotation et documents par société | Fait pour la facturation | À appliquer aux autres modules | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Isoler les sociétés entre elles | Fait, clients et produits communs par choix | | API et RLS : réussi | VERIFIED_OPERATIONAL |
| Devise et règles fiscales par société | Devise et pays enregistrés | Facturation en euros et TVA française seulement | API : refus réussi | PARTIALLY_IMPLEMENTED |

## Journal d'audit

- Fichiers : `frontend/src/company/AuditLog.tsx`. Base : `audit.events`, `audit.list_events`. API : `/api/v1/tenants/{id}/audit`
- Droits : `audit.read`. Ajout seul, même pour le backend

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Consulter les événements de l'entreprise | Fait | Filtres et export | API et navigateur : réussi | VERIFIED_OPERATIONAL |
| Tracer les actions sensibles | Entreprises, membres, documents émis, paiements | Clients, produits et paramètres de facturation | API : réussi | PARTIALLY_IMPLEMENTED |

## Facturation

- Fichiers : `backend/app/modules/billing/`, `frontend/src/billing/`. Base : schéma `billing`. API : `/api/v1/tenants/{id}/billing`
- Droits : `finance.read` et `finance.manage`, par société

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Clients et produits | Fait, avec import, export Excel et trace dans le journal d'audit. Un produit relié à un article sort du stock à l'émission de la facture | Retour en stock automatique après un avoir | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Devis, facture, avoir | Fait, numérotation sans trou, documents figés | Acomptes, factures récurrentes | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Paiements partiels et annulation | Fait | Remboursements | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| PDF | Fait | Logo, relecture par un expert-comptable | API et contrôle visuel : réussi | VERIFIED_OPERATIONAL |
| Tableau de bord | Données réelles | Choix de l'année à l'écran | API : réussi | VERIFIED_OPERATIONAL |
| Envoi par e-mail et relances | Fait : devis, factures et avoirs en pièce jointe, textes modifiables par société, relances automatiques en trois temps (éteintes par défaut), pause par facture, historique | Service d'envoi réel, suivi des e-mails refusés par le destinataire | Navigateur et API avec un serveur d'e-mails local : réussi | IMPLEMENTED_NEEDS_TESTING |
| Factures électroniques émises | Factur-X (PDF/A-3 et XML), avec autoliquidation, export et livraison dans l'Union | Acomptes, factures aux particuliers | Règles EN 16931 et règles françaises publiées, veraPDF, navigateur et API : réussi | IMPLEMENTED_NEEDS_TESTING |
| Factures électroniques reçues | Factur-X, CII et UBL lus sans OCR, facture fournisseur préremplie | Lignes de facture | API, avec des factures fabriquées : réussi | IMPLEMENTED_NEEDS_TESTING |
| Transmission par une plateforme agréée | | Tout, plateforme à choisir | Aucun | BLOCKED_BY_DEPENDENCY |

## Documents

- Fichiers : `backend/app/modules/documents/`, `frontend/src/documents/Files.tsx`. Base : schéma `documents`. API : `/api/v1/tenants/{id}/documents`
- Droits : ceux du module du document (par exemple `hr.contract.read` pour la RH), par société

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Identifiant unique et immuable, rangement par entreprise, société et module | Fait | | API : réussi | VERIFIED_OPERATIONAL |
| Ajout, versions, téléchargement, archivage, restauration | Fait, taille réglable jusqu'à 25 Mo | Aperçu | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Isolation, droits par module, confidentialité | Fait | | API : réussi | VERIFIED_OPERATIONAL |
| Contrôle du type réel et de l'empreinte du fichier | Fait à l'envoi et à la lecture | | API : réussi | VERIFIED_OPERATIONAL |
| Antivirus à l'envoi | ClamAV, si son adresse est sur le serveur. Refus au choix quand il ne répond pas | Nouveau contrôle des anciens fichiers | Un vrai ClamAV refuse le fichier d'essai EICAR, navigateur : réussi | VERIFIED_OPERATIONAL |
| Contrôle d'intégrité (absent, altéré, envoi inachevé) | Fait, avec un écran | Exécution planifiée | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Partage avec un collègue, en consultation ou en modification | Fait, même sans droit sur le module. La personne reçoit une notification et un e-mail avec le lien. Modifier veut dire ajouter une version | Partage avec un service entier, modification du fichier à l'écran | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Commentaires et validation | Fait, avec une licence par personne. La validation porte sur une version | Étapes successives, commentaires placés sur la page | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Signature électronique d'un PDF | Signature simple. Lien personnel, code par e-mail, ordre au choix, relances, refus, expiration, dossier de preuve ajouté au fichier signé. Sceau numérique si un certificat est placé sur le serveur | Signature avancée ou qualifiée (il faut un prestataire de confiance), horodatage par un tiers | Navigateur et API : réussi, sceau vérifié avec un certificat d'essai. Aucun fournisseur d'e-mails réel branché | IMPLEMENTED_NEEDS_TESTING |
| Partage en lecture avec un invité sans compte | Lien personnel par e-mail ou à copier, durée limitée, code facultatif, pages marquées au nom de l'invité, téléchargement au choix, retrait immédiat | Affichage de Word et Excel à l'écran | Navigateur et API : réussi. Aucun fournisseur d'e-mails réel branché | PARTIALLY_IMPLEMENTED |
| Fournisseurs de stockage | Supabase Storage, dossier ou partage réseau, S3, Azure Blob. Le choix se fait sur le serveur | Déplacement des anciens fichiers d'un service à l'autre | S3 essayé avec le service S3 de Supabase, Azure avec son simulateur officiel : réussi. Pas encore avec un vrai compte | IMPLEMENTED_NEEDS_TESTING |
| Durées de conservation et suppression définitive | Durée par module, date ou blocage par document, rappel mensuel, suppression décidée par un administrateur. L'empreinte et la trace restent | Durée qui part d'un événement, comme la fin d'un contrat, à saisir à la main. Durées à faire confirmer | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Sauvegarde de la base, des comptes et des fichiers | Chaque jour ou à la demande, nombre gardé réglable, contrôle des empreintes, alerte par e-mail, restauration en une commande | Chiffrement des copies par CNG (à faire par le disque), copie automatique sur un autre site | Restauration réelle sur un second Supabase local vide : connexion, facture, documents et écriture réussis. Jamais essayée en ligne | IMPLEMENTED_NEEDS_TESTING |

## Lecture automatique (OCR)

- Fichiers : `backend/app/worker.py`, `backend/app/modules/documents/reading.py`, `frontend/src/documents/Reading.tsx`. Base : `documents.ocr_*`. API : `/documents/{id}/reading`, `/supplier-invoices/read`, `/document-reading` pour le Pilote
- Droits : ceux du document. Le Pilote voit des chiffres, jamais le contenu. Rien n'est envoyé à un service extérieur

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Lecture de chaque document ajouté | Fait : PDF, scans, photos, Word, Excel, PowerPoint, texte. Tesseract sur le serveur | Écriture manuscrite, tableaux, détection de la langue | Navigateur et API : réussi, avec des scans fabriqués. Pas encore essayé sur de vraies factures | IMPLEMENTED_NEEDS_TESTING |
| File de traitement, nouveaux essais, reprise après un arrêt | Fait, plusieurs programmes possibles en parallèle | Priorités, service extérieur de secours | API : réussi | PARTIALLY_IMPLEMENTED |
| Type de document et champs d'une facture, avec une note de confiance | Fait par règles, clés SIREN et IBAN contrôlées, totaux recoupés | Champs des autres documents, lignes de facture | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Vérification, correction, refus, nouvelle lecture | Fait, corrections tracées | Document affiché à côté des champs | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Recherche dans le texte | Fait, selon les droits. Passages sans accents ni terminaisons | Fautes de frappe | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Facture fournisseur préremplie | Fait, fournisseur reconnu par SIREN ou IBAN | Création du fournisseur, rapprochement avec la commande | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Réglages et suivi par le Pilote | Fait | Azure, AWS et Google, coûts, réglages par entreprise | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |

## Ressources humaines, temps et notes de frais

- Fichiers : `backend/app/modules/people/`, `frontend/src/people/`. Base : `hr.*`, `time_tracking.*`, `finance.expenses`. API : `/employees`, `/departments`, `/leave`, `/timesheets`, `/expenses`
- Droits : `hr.employee.read`, `hr.employee.manage`, `hr.leave.approve`, `hr.time.approve`, `finance.manage`, par société, et le responsable direct ou indirect du salarié

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Fiches salariés, services, hiérarchie, lien avec un compte | Fait, avec droits par société | Pièces jointes, organigramme | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Chacun ne voit que ce qui le concerne | Fait. Les tables ne sont plus lisibles depuis le navigateur | | API : réussi | VERIFIED_OPERATIONAL |
| Demande, validation, refus motivé, annulation d'un congé | Fait, demi-journées et 11 jours fériés de métropole. Calendrier du mois : les collègues voient une absence sans son motif, réglable | Temps partiel, Alsace-Moselle | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Contrats : CDI, CDD, alternance, stage | Brouillon, signature constatée, fin motivée, fichier. Passe à « signé » tout seul quand tous ont signé le fichier. Un seul contrat signé à la fois, motif et date de fin exigés pour un CDD | Modèles, avenants, calcul de la durée maximale | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Salaires | Historique du brut mensuel, vu des RH et du salarié seulement | Primes, grilles | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Soldes de congés | Crédit manuel, individuel ou collectif, et acquisition automatique chaque mois : prorata d'embauche et de départ, part acquise pendant une absence, arrondi annuel, détail de chaque solde | Équivalences légales (4 semaines pour un mois), perte ou report des jours non pris, relecture par un spécialiste de la paie | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Feuilles de temps par semaine | Fait, avec validation et temps par projet | Centres de coût, heures supplémentaires, export | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Notes de frais avec justificatif | Fait, avec validation, suivi du remboursement et écritures. TVA récupérable, part du carburant réglable. Barème kilométrique officiel de 2026 selon le véhicule et la distance de l'année, ou prix fixe | Nouveau barème à ajouter chaque année, lecture automatique du justificatif | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |

## Achats et stock

- Fichiers : `backend/app/modules/procurement/`, `backend/app/modules/inventory/`, `frontend/src/purchasing/`, `frontend/src/stock/`. API : `/suppliers`, `/purchase-orders`, `/supplier-invoices`, `/stock`
- Droits : `procurement.read`, `procurement.manage`, `procurement.approve`, `inventory.read`, `inventory.manage`, et `finance.manage` pour les paiements, par société

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Fournisseurs, IBAN contrôlé, changement d'IBAN tracé | Fait | Évaluation, contacts multiples | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Commande, validation par une autre personne à partir d'un montant réglable, envoi, annulation, clôture | Fait, avec PDF, envoi par e-mail au fournisseur et suivi de l'envoi. Validation à plusieurs niveaux par les circuits | Demandes d'achat, vrai fournisseur d'e-mails | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Réception partielle ou totale, entrée en stock automatique | Fait | Retours fournisseur | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Factures fournisseurs, fichier, écart entre facturé et reçu, validation, paiement constaté | Fait. Avoirs, déduits d'une facture ou remboursés, paiements en plusieurs fois, annulation d'un paiement, paiement partiel depuis la banque, écritures et lettrage automatiques | Lignes de facture, fichier de virement | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Stock par entrepôt, coût moyen pondéré, seuils, inventaire, transferts | Fait. Le stock ne peut pas devenir négatif, même avec des sorties simultanées. Sortie à l'émission d'une facture, alerte sous le seuil, brouillons de commande par fournisseur habituel | Lots, numéros de série, réservations | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |

## Comptabilité

- Fichiers : `backend/app/modules/accounting/`, `frontend/src/accounting/`. Base : schéma `finance`. API : `/accounting`
- Droits : `finance.read`, `finance.manage` pour les brouillons et le lettrage, `finance.post` pour valider, verrouiller et clôturer, par société
- À faire relire par un expert-comptable avant tout usage réel

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Plan comptable français et journaux | 57 comptes de base, ajout libre | Import d'un plan existant | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Écritures équilibrées, validation définitive, annulation par écriture inverse | Fait. Une écriture validée est bloquée aussi dans la base | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Reprise des factures, avoirs, règlements, achats et frais | Fait, en brouillons à relire. TVA des services due au paiement du client, sauf option pour les débits | Stocks, paie | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Balance, grand livre, résultat | Fait, balance exportée vers Excel | | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Déclaration de TVA | Lignes de la 3310-CA3 calculées, crédit reporté ou remboursé, écriture de fin de période, annulation de la dernière | Envoi à l'administration (à recopier sur impots.gouv.fr), déclaration annuelle CA12, Corse et outre-mer | Navigateur et API : réussi. Relecture par un expert-comptable à faire | IMPLEMENTED_NEEDS_TESTING |
| Bilan et compte de résultat | Fait, avec l'exercice précédent et un PDF | Annexe, liasse fiscale | Navigateur et API : réussi, équilibre contrôlé sur 200 comptabilités tirées au hasard. Relecture par un expert-comptable à faire | IMPLEMENTED_NEEDS_TESTING |
| Rapprochement bancaire | Relevés OFX, CAMT.053 et CSV, rapprochement automatique (écart de dates réglable), règlement d'une facture ou écriture depuis la banque, comptes proposés, état de rapprochement | Connexion directe à la banque, essai avec de vrais relevés | Navigateur et API avec des relevés fabriqués : réussi | IMPLEMENTED_NEEDS_TESTING |
| Lettrage | Automatique pour les opérations reprises, manuel sinon | | API : réussi | VERIFIED_OPERATIONAL |
| Exercices, verrouillage, clôture, à-nouveaux et affectation du résultat | Fait. L'affectation est guidée : réserve légale proposée, autres réserves, dividendes, report. Elle crée un brouillon | Acomptes sur dividendes, retenues sur les dividendes | Navigateur et API : réussi. La clôture n'a été jouée que par l'API. Relecture par un expert-comptable à faire | IMPLEMENTED_NEEDS_TESTING |
| Immobilisations et amortissements | Fait : linéaire au jour près, plan de chaque bien, écriture de l'exercice en brouillon, vente ou mise au rebut | Dégressif, amortissement fiscal différent, création depuis une facture fournisseur, reprise d'un fichier | Navigateur et API : réussi. Relecture par un expert-comptable à faire | IMPLEMENTED_NEEDS_TESTING |
| Export FEC | 18 colonnes, tabulations | Contrôle avec l'outil Test Compta Demat de l'administration | Navigateur et API : réussi | IMPLEMENTED_NEEDS_TESTING |

## CRM

- Fichiers : `backend/app/modules/crm/`, `frontend/src/crm/`. Base : schéma `crm`. API : `/crm`
- Droits : `crm.read` et `crm.manage`. Les prospects, contacts et clients sont communs aux sociétés, une opportunité appartient à une société

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Prospects et conversion en client, contact et opportunité | Fait. Doublons possibles signalés pendant la saisie : SIREN, nom, e-mail, téléphone | Formulaire web, fusion de deux fiches | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Opportunités par étape, montant probable, raison d'une perte | Fait | Étapes réglables, glisser-déposer, prévisions par mois | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Devis créé depuis une opportunité | Fait, en brouillon. Il faut aussi `finance.manage`. Devis accepté : l'opportunité est gagnée, réglable |  | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Activités à faire et historique du client | Fait. Les montants ne sont montrés qu'avec `finance.read` | Rappels, agenda, e-mails reçus et envoyés | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |

## Projets

- Fichiers : `backend/app/modules/projects/`, `frontend/src/projects/`. Base : schéma `projects`, `time_tracking.time_entries`. API : `/projects`
- Droits : `projects.read` et `projects.manage` par société. Sans ces droits, chacun voit les projets de son équipe. Le chef de projet gère les tâches et les jalons

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Projets, équipe, client, opportunité gagnée | Fait. Un projet se duplique avec ses tâches, ses jalons et son équipe | Pièces jointes depuis le projet | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Tâches et jalons, retards | Fait. Le responsable d'une tâche la fait avancer | Dépendances, diagramme de Gantt, notifications | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Temps passé, comparé au temps prévu | Fait, depuis les feuilles de temps validées. Coût du temps, achats, frais, facturé et marge, par projet et pour tous | Facturation du temps passé, avancement en pourcentage | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |

## Rapports

- Fichiers : `backend/app/modules/reports/`, `frontend/src/reports/`. Base : `reports.*`. API : `/reports`
- Droits : ceux des données lues, par société

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Rapports finance, achats, stock, RH, CRM et projets | 11 rapports, par période et par société | Rapports sur l'IA | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Export | Excel (vraies dates et vrais montants) et CSV au format français | PDF, envoi planifié | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Rapports sur mesure | 15 sources de données au choix. Colonnes, regroupement (mois, trimestre, année), somme, moyenne, minimum, maximum, nombre, filtres, tri, période glissante, graphique en barres, copie, partage dans l'entreprise et CSV jusqu'à 50 000 lignes. Envoi en Excel par e-mail à soi ou à des collègues, chaque jour, chaque lundi ou le premier du mois, avec les droits de chacun | Croiser deux sources, formules entre colonnes, tableaux croisés, tableaux de bord | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |

## Paie

- Fichiers : `backend/app/modules/payroll/`, `frontend/src/people/Payroll.tsx`. Base : `payroll.*`. API : `/payroll`
- Droits : `payroll.read`, `payroll.manage`, `payroll.approve`, par société. Un salarié voit ses bulletins remis

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Éléments du mois | Salaire, entrées et sorties, absences, heures validées, frais, primes et heures supplémentaires | Acquisition des congés, repos compensateur | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Validation du mois | Par une autre personne, puis les éléments sont figés | | Navigateur et API : réussi | VERIFIED_OPERATIONAL |
| Export pour le logiciel de paie | CSV avec une ligne par salarié | Formats propres à Silae, Sage ou PayFit | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Bulletins PDF remis aux salariés | Fait, avec notification | Envoi groupé, coffre-fort numérique, refus du bulletin électronique | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Calcul des cotisations, de l'impôt et du net, DSN | | Tout : à confier à un logiciel de paie agréé | Aucun | NOT_IMPLEMENTED |

## Notifications

- Fichiers : `backend/app/modules/notifications/`, `backend/app/mail.py`, `backend/app/worker.py`, `frontend/src/company/Notifications.tsx`. Base : `core.notifications`. API : `/notifications`
- Droits : chacun lit seulement les siennes

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Demandes à valider et réponses | Fait pour les congés, le temps, les frais, les commandes, les factures fournisseurs, les tâches et les activités |  | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Rappels de dates | Fait : factures en retard, factures à payer, fins de contrat et d'essai, tâches, activités. Délais réglables. Stock bas signalé au moment où l'article passe sous son seuil | | API : réussi | PARTIALLY_IMPLEMENTED |
| E-mail pour ce qui n'est pas lu | Fait, un seul message par personne, cinq essais, chacun peut le couper | Modèles, plusieurs fournisseurs, suivi des rejets, webhooks | Vrai envoi vers une boîte de test locale : réussi. Aucun fournisseur réel branché | IMPLEMENTED_NEEDS_TESTING |

## Agents IA

- Fichiers : `backend/app/modules/ai/`, `backend/app/worker.py`, `frontend/src/agents/`. Base : `ai.*`. API : `/ai` pour le Pilote, `/tenants/{id}/ai`
- Droits : opérateur CNG pour les fournisseurs, modèles et agents. Pour les personnes : module `ai`, accord de l'entreprise et licence « Agents IA »
- Tout est éteint par défaut. Les réponses ont été testées avec un serveur local qui imite les deux types d'API, **jamais avec un vrai fournisseur**.

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Fournisseurs et modèles | Anthropic et toute API compatible OpenAI, prix, quota du jour, priorité, essai manuel. Les clés restent sur le serveur | Images, découverte des modèles gratuits, contrôle de santé planifié | Navigateur et API avec un faux fournisseur : réussi | IMPLEMENTED_NEEDS_TESTING |
| Choix automatique du modèle | Gratuit d'abord, moins cher ou meilleure qualité. Relais si un fournisseur échoue | Choix selon la durée de réponse, règles personnalisées | API : réussi | PARTIALLY_IMPLEMENTED |
| Budgets | Par mois, pour CNG et par entreprise, et demandes par personne et par jour | Alertes avant la limite, budget par agent. Plusieurs programmes en parallèle peuvent dépasser d'un appel chacun | API : réussi | PARTIALLY_IMPLEMENTED |
| Agents | Consignes, outils, limites et version gérés par le Pilote. 5 exemples inactifs | Agents spécialisés de tous les métiers, retour à une version | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Plusieurs agents ensemble | Un agent en consulte d'autres, choisis par le Pilote, dans la même demande : un seul niveau, 8 consultations au maximum, jusqu'à 4 en même temps, mêmes droits et mêmes budgets. Un programme traite 3 demandes à la fois | Plusieurs niveaux | Navigateur et API, avec un faux fournisseur : réussi | IMPLEMENTED_NEEDS_TESTING |
| Recherche dans les documents (RAG) | Passages avec page et titre d'article. Mots exacts sans fournisseur, sens en plus si l'entreprise l'accepte, droits appliqués avant le classement, seuils et tailles réglables. Lecture refusée écartée | Autres données que les documents, reclassement par un second modèle, index approché au-delà de quelques centaines de milliers de passages | API et navigateur, avec multilingual-e5-small en local : 40 questions sur 40 dans les cinq premiers, 35 en premier, sur un petit jeu d'essai écrit pour l'occasion. Pas encore sur de vrais documents | IMPLEMENTED_NEEDS_TESTING |
| Sources des réponses | Numéros cliquables, passage affiché selon les droits du jour, références inventées retirées, nombres absents des données signalés | Vérifier que chaque phrase dit bien ce que dit son passage | API et navigateur, avec un faux modèle de réponse : réussi | IMPLEMENTED_NEEDS_TESTING |
| Mesure de la recherche | Questions de test par entreprise, avec ou sans réponse, seuil conseillé, documents couverts, en échec ou lus en partie | Mesure de la qualité des réponses, historique des mesures | API et navigateur : réussi | IMPLEMENTED_NEEDS_TESTING |
| Outils | 6 outils de lecture (documents, rapports, projets, notifications) et 2 propositions (tâche, commentaire), avec les droits de la personne | Outils des autres modules | API : réussi | PARTIALLY_IMPLEMENTED |
| Accord humain | Toute écriture attend l'accord de la personne, puis revérifie ses droits | Accord par une autre personne selon le risque | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Données confidentielles | Refusées, sauf accord de l'entreprise et du Pilote pour ce fournisseur, suite de l'échange comprise | Masquage des données personnelles | API : réussi | PARTIALLY_IMPLEMENTED |
| Échanges | Privés, suite d'un échange, annulation, effacement, durée de conservation réglable | Mémoire longue | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Planification | Chaque jour, lundi ou premier du mois, pause, notification avec lien | Déclenchement par événement, heures libres, tableau de bord du Pilote, reprise après échec | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Suivi du Pilote | Coûts par entreprise et 50 dernières demandes, sans leur contenu | Évaluation de la qualité, alertes | Navigateur : réussi | PARTIALLY_IMPLEMENTED |

## Circuits de validation

- Fichiers : `backend/app/modules/workflow/`, `frontend/src/approvals/`. Base : `workflow.*`. API : `/tenants/{id}/approvals`
- Droits : `workflow.manage` et module `workflows` pour les circuits. Chaque membre voit ce qui attend sa décision et ses propres demandes.

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Circuits par entreprise | Commandes, factures fournisseurs, notes de frais et congés, par société et à partir d'un montant ou d'un nombre de jours. 10 étapes au maximum : responsable direct, rôle ou personne | Conditions par catégorie, étapes en parallèle, devis, documents et temps | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Décision | Étape par étape, refus motivé, notification avec lien. Le module reçoit le résultat et sa règle habituelle s'efface. Remplacement pendant une absence, avec ou sans circuit, tracé |  | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Protection | Personne ne valide sa demande. Une étape vide revient à un administrateur. Une facture corrigée recommence le circuit | Aucun | API : réussi | VERIFIED_OPERATIONAL |
| Relances | Délai réglable par entreprise | Escalade vers une autre personne | API : réussi | PARTIALLY_IMPLEMENTED |

## Smart Workflow et Smart Structure

- Fichiers : `backend/app/modules/workflow/structures.py`, `backend/app/modules/ai/builder.py`, `frontend/src/smart/`. Base : `workflow.structures`, `workflow.records`, `workflow.prompt_models`. API : `/structures`, `/prompt-models`
- Droits : `workflow.manage` et module `workflows` pour créer, avec la licence « Agents IA » pour passer par un prompt. Les droits de chaque objet décident qui remplit et qui voit les fiches
- Les deux agents sont éteints par défaut. Ils ont été testés avec un faux fournisseur, **jamais avec un vrai modèle**

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Circuit créé ou modifié par un prompt | Fait. Le détail complet est montré, rien n'est créé sans accord | Conditions par catégorie, étapes en parallèle, déclenchement d'actions | Navigateur et API, avec un faux fournisseur : réussi | IMPLEMENTED_NEEDS_TESTING |
| Objet, champs, droits et validation créés par un prompt | Fait, en une seule proposition. Modification possible | Qualité à mesurer avec un vrai modèle | Navigateur et API, avec un faux fournisseur : réussi | IMPLEMENTED_NEEDS_TESTING |
| Objet créé ou modifié à la main | 10 types de champs, dont liste, personne et lien vers un autre objet | Pièces jointes, calculs, lien avec les clients et fournisseurs | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Fiches : saisie, recherche, correction, validation | Fait, par société et selon les droits de l'objet. Une fiche validée ne change plus | Export, import, rapports sur mesure | Navigateur et API : réussi | PARTIALLY_IMPLEMENTED |
| Modèles de prompts à compléter | 8 modèles de CNG, et ceux de chaque entreprise | Modèles de CNG modifiables par le Pilote, partage entre entreprises | Navigateur (utilisation) et API : réussi | PARTIALLY_IMPLEMENTED |

## Conformité et réversibilité

- Fichiers : `backend/app/modules/exports/`, `frontend/src/company/ExportData.tsx`, `frontend/src/pages/Legal.tsx`. API : `/tenants/{id}/export`, `/legal`

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Export de toutes les données d'une entreprise | Une archive lisible par un autre logiciel, puis les fichiers par parties. Tous les droits exigés, trace dans l'audit | Export planifié | API : réussi | VERIFIED_OPERATIONAL |
| Mentions légales et données personnelles | Page publique, identité de l'éditeur dans les réglages | Identité à remplir, relecture juridique, contrats de vente et de sous-traitance | API : réussi | PARTIALLY_IMPLEMENTED |
| Effacement des données d'une personne | Suppression définitive des documents | Salariés, prospects et comptes | Aucun | PARTIALLY_IMPLEMENTED |
| Logiciel de caisse (article 286 du CGI) | Paiements impossibles à modifier dans la base | Clôtures périodiques et archives, attestation de l'éditeur. À trancher si des clients encaissent des particuliers | Aucun | NOT_IMPLEMENTED |

## Déploiement et documentation

- Fichiers : `docker-compose.yml`, `backend/Dockerfile`, `frontend/Dockerfile`, `frontend/nginx.conf.template`, `docs/en/`

| Fonction et comportement attendu | Existant et réalisé | Manquant | Test et résultat | Statut |
|---|---|---|---|---|
| Images de l'API, du lecteur de documents et du site | Construites et démarrées ensemble, sans compte administrateur, avec les en-têtes de sécurité | Certificat HTTPS, hébergement | Navigateur sur ces images : connexion et QR code réussis | IMPLEMENTED_NEEDS_TESTING |
| Vérifications de GitHub | Tests, dépendances vulnérables, construction des images | Déploiement automatique, volontairement absent | Voir la dernière exécution sur GitHub | VERIFIED_OPERATIONAL |
| Guide des utilisateurs | Page Aide dans l'application : un chapitre par page du menu, recherche, seulement les pages de la personne. Le point d'interrogation ouvre le chapitre de la page en cours | Captures d'écran, vidéos, autres langues | Navigateur : réussi. Un test vérifie que chaque mot d'écran cité existe | VERIFIED_OPERATIONAL |
| Documentation technique en anglais | Architecture, sécurité, API, développement, déploiement, exploitation | Dictionnaire de données | Relecture | PARTIALLY_IMPLEMENTED |

## Défauts corrigés dans ce cycle

- L'offre et la limite d'utilisateurs n'étaient appliquées nulle part.
- L'administrateur d'une entreprise ne pouvait pas inviter ses collègues.
- Un compte existant ne pouvait pas rejoindre une deuxième entreprise.
- Le journal d'audit n'était visible nulle part.

## Priorités

1. Avec le propriétaire du projet : base en ligne, plateforme agréée, vrai service d'e-mails et vrai fournisseur d'IA.
