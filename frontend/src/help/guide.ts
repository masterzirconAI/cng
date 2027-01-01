/** The user guide. `page` is a page of the menu: a member only sees the chapters of the pages they can open.
 *  Words between ** are the exact words on the screen; a test checks that they still exist. */
export type Topic = { title: string; text?: string; steps?: string[]; note?: string };
export type Chapter = { page: string; title: string; intro: string; topics: Topic[] };

export const GUIDE: Chapter[] = [
  { page: "", title: "Premiers pas", intro: "Ce que tout le monde utilise : se connecter, se repérer, retrouver une fiche.", topics: [
    { title: "Se connecter la première fois", steps: ["Ouvrez le lien de l'e-mail d'invitation.", "Choisissez votre mot de passe.", "Vous arrivez sur l'accueil de votre entreprise."], note: "Mot de passe perdu ? Sur la page de connexion, choisissez **Mot de passe oublié ?**" },
    { title: "Se repérer", text: "Le menu est à gauche. Sur un téléphone, il s'ouvre avec **Menu**, en bas de l'écran. Il ne montre que les pages auxquelles vous avez droit. L'accueil montre ce qui vous attend." },
    { title: "Retrouver une page ou une fiche", text: "Touchez **Rechercher**, en haut de l'écran ou en bas sur un téléphone. Sur un clavier : Ctrl et K. Tapez un nom de client, un numéro de facture ou un nom de page." },
    { title: "Protéger son compte", steps: ["Ouvrez **Mon compte**, en bas du menu.", "Activez la double authentification et suivez les étapes avec une application de codes sur votre téléphone."], note: "Votre entreprise peut rendre cette protection obligatoire." },
  ] },
  { page: "notifications", title: "Notifications", intro: "Ce qu'on attend de vous et ce qui a changé.", topics: [
    { title: "Lire ses notifications", text: "Touchez une notification pour ouvrir la fiche concernée. **Tout marquer comme lu** vide la liste des nouveautés. Vous choisissez sur la même page si vous les recevez aussi par e-mail." },
  ] },
  { page: "opportunities", title: "Opportunités", intro: "Les affaires en cours, de la première discussion à la signature.", topics: [
    { title: "Suivre une affaire", steps: ["**Nouvelle opportunité** : choisissez le client, le montant attendu et la date prévue.", "Changez l'étape quand l'affaire avance.", "**Créer un devis** prépare le devis de cette affaire."], note: "Quand le client accepte le devis, l'affaire passe à gagnée toute seule. Ce choix se change dans les réglages de l'entreprise." },
  ] },
  { page: "leads", title: "Prospects", intro: "Les entreprises qui ne sont pas encore clientes.", topics: [
    { title: "Ajouter un prospect", steps: ["**Nouveau prospect**, puis le nom de l'entreprise.", "Si une fiche ressemble, CNG la montre avec la raison. Vous décidez.", "**Enregistrer**."] },
    { title: "En faire un client", text: "**Convertir en client** crée le client, son contact et une première opportunité. Vous pouvez aussi choisir un client déjà connu. Rien n'est à ressaisir." },
  ] },
  { page: "activities", title: "Activités", intro: "Appels, rendez-vous et tâches à faire pour vos clients.", topics: [
    { title: "Prévoir une activité", steps: ["**Nouvelle activité** : choisissez le type, la date et la personne qui s'en charge.", "Cochez-la quand elle est faite. Elle reste dans l'historique du client."] },
  ] },
  { page: "relations", title: "Relation client", intro: "Tout ce qui concerne un client au même endroit.", topics: [
    { title: "Lire la fiche d'un client", text: "La fiche réunit ses contacts, ses affaires, ses activités et son historique. Les montants ne sont visibles que par les personnes qui ont droit aux chiffres." },
    { title: "Ajouter une personne", text: "**Nouveau contact** enregistre un interlocuteur avec son téléphone et son e-mail." },
  ] },
  { page: "quotes", title: "Devis", intro: "Du devis à la facture sans ressaisie.", topics: [
    { title: "Faire un devis", steps: ["**Nouveau devis**, puis le client et les lignes.", "**Enregistrer le brouillon**. Il peut encore changer.", "**Émettre** lui donne son numéro. Ensuite, il ne change plus.", "**Envoyer par e-mail** ou **Télécharger le PDF**."] },
    { title: "Quand le client répond", steps: ["Ouvrez le devis et choisissez **Accepté** ou **Refusé**.", "**Facturer** prépare la facture avec les mêmes lignes."] },
  ] },
  { page: "invoices", title: "Factures", intro: "Émettre, envoyer, encaisser et relancer.", topics: [
    { title: "Émettre une facture", steps: ["Partez d'un devis accepté, ou créez une facture directement.", "Relisez le brouillon : client, lignes, TVA, échéance.", "**Émettre**, puis confirmez. Le numéro est définitif."], note: "La loi interdit de modifier ou de supprimer une facture émise. Pour la corriger, utilisez **Créer un avoir**." },
    { title: "Enregistrer un paiement", steps: ["Ouvrez la facture.", "Indiquez le montant, la date et le moyen.", "**Enregistrer le paiement**. Un paiement partiel laisse le reste à payer."] },
    { title: "Relancer un client", text: "**Relancer** prépare un message. Les relances automatiques, en trois temps, s'allument dans Administration, page Réglages. Vous pouvez les mettre en pause pour une facture." },
    { title: "Ranger une facture dans un projet", text: "Choisissez le projet sur la fiche du devis ou de la facture. Le montant entre alors dans la marge du projet." },
  ] },
  { page: "customers", title: "Clients", intro: "Les fiches utilisées par les devis et les factures.", topics: [
    { title: "Ajouter un client", steps: ["**Nouveau client**, puis la raison sociale et l'adresse.", "Le SIREN est obligatoire pour une entreprise française.", "Si la fiche existe peut-être déjà, CNG vous le dit pendant la saisie."] },
    { title: "Reprendre un fichier", text: "**Importer** lit un fichier Excel ou CSV. Vous voyez le résultat avant de confirmer." },
  ] },
  { page: "products", title: "Produits", intro: "Votre catalogue : biens et services, avec leur prix et leur TVA.", topics: [
    { title: "Ajouter un produit", text: "**Nouveau produit** enregistre le nom, le prix hors taxes et le taux de TVA. Vous le choisissez ensuite dans les lignes d'un devis ou d'une facture." },
  ] },
  { page: "orders", title: "Commandes", intro: "Ce que vous commandez à vos fournisseurs.", topics: [
    { title: "Passer une commande", steps: ["**Nouvelle commande** : fournisseur, lignes et prix.", "**Envoyer pour validation**. À partir d'un certain montant, une autre personne doit l'accepter.", "**Envoyer au fournisseur** par e-mail, avec le PDF."] },
    { title: "Recevoir la marchandise", steps: ["**Recevoir la livraison** et indiquez les quantités reçues.", "Le stock augmente tout seul pour les articles suivis."] },
  ] },
  { page: "supplier_invoices", title: "Factures fournisseurs", intro: "Ce que vous devez, et quand.", topics: [
    { title: "Enregistrer une facture reçue", steps: ["**Enregistrer une facture** : fournisseur, numéro, dates et montants.", "Joignez le fichier.", "Rattachez-la à sa commande : CNG vous prévient si le fournisseur facture plus que ce que vous avez reçu."] },
    { title: "Payer", text: "**Enregistrer un paiement** accepte un paiement en plusieurs fois. CNG note le paiement, mais ne fait pas le virement." },
    { title: "Avoir d'un fournisseur", text: "**Enregistrer un avoir** diminue ce que vous lui devez." },
  ] },
  { page: "suppliers", title: "Fournisseurs", intro: "Les fiches utilisées par les commandes et les factures reçues.", topics: [
    { title: "Ajouter un fournisseur", text: "**Nouveau fournisseur**, ou **Importer** pour reprendre un fichier." },
  ] },
  { page: "stock", title: "Stock", intro: "Ce que vous avez, où, et ce qu'il faut recommander.", topics: [
    { title: "Suivre un article", steps: ["**Nouvel article** : nom, unité et seuil d'alerte.", "Les livraisons l'augmentent, les ventes et les sorties le diminuent."] },
    { title: "Corriger après un inventaire", text: "**Mouvement de stock**, puis saisissez la quantité comptée. CNG calcule l'écart et garde l'historique." },
  ] },
  { page: "dashboard", title: "Tableau de bord", intro: "Les chiffres de l'activité.", topics: [
    { title: "Lire les chiffres", text: "Le tableau montre le facturé, l'encaissé et les retards. Si vous avez plusieurs sociétés, choisissez-en une en haut de la page." },
  ] },
  { page: "accounting", title: "Comptabilité", intro: "Écritures, banque, TVA et comptes annuels. Faites relire vos comptes par votre expert-comptable.", topics: [
    { title: "Commencer", steps: ["Dans **Exercices**, créez le premier exercice.", "Dans **Écritures**, **Reprendre les opérations** transforme vos factures, achats et frais en brouillons.", "Relisez, puis validez. Une écriture validée ne change plus : elle s'annule par une autre écriture."] },
    { title: "Rapprocher la banque", steps: ["Dans **Banque**, **Ajouter une banque**.", "**Charger le relevé** (OFX, CAMT.053 ou CSV).", "CNG rapproche ce qui est certain et propose le reste."] },
    { title: "Préparer la TVA", text: "L'onglet **TVA** calcule les cases de la déclaration CA3. **Arrêter la déclaration** fige les montants et passe l'écriture. Vous les reportez ensuite sur impots.gouv.fr : CNG n'envoie rien à l'administration." },
    { title: "Amortir un bien", steps: ["Dans **Immobilisations**, **Nouvelle immobilisation** : compte, prix hors taxes, mise en service et durée.", "Touchez son nom pour voir son plan, année par année.", "En fin d'exercice, **Écrire les amortissements en brouillon**."], note: "Bien vendu ou jeté : ouvrez-le et choisissez **Écrire la sortie en brouillon**. Faites aussi la facture de vente." },
    { title: "Clôturer et affecter le résultat", steps: ["Validez tous les brouillons de l'année.", "Dans **Exercices**, **Clôturer**. C'est définitif.", "Après l'assemblée, **Affecter le résultat** : réserve légale, autres réserves, dividendes. Le reste est reporté."] },
    { title: "Donner les comptes à l'expert-comptable", text: "**Exporter le FEC** produit le fichier des écritures au format de l'administration. Le bilan et le compte de résultat se téléchargent en PDF." },
  ] },
  { page: "reports", title: "Rapports", intro: "Des tableaux prêts, et les vôtres.", topics: [
    { title: "Ouvrir un rapport prêt", text: "Choisissez le rapport et la période, puis **Exporter vers Excel** si besoin." },
    { title: "Construire le sien", steps: ["**Rapports sur mesure**, puis **Créer un rapport**.", "Choisissez les données, les colonnes, les calculs et les filtres.", "Donnez-lui un nom et enregistrez. Partagé, il montre à chacun ses propres droits."] },
    { title: "Le recevoir par e-mail", text: "Ouvrez un rapport enregistré. Sous **Envoi par e-mail**, choisissez chaque jour, chaque lundi ou le premier du mois. L'auteur d'un rapport partagé peut aussi choisir des collègues." },
  ] },
  { page: "employees", title: "Salariés", intro: "Les fiches du personnel et les services.", topics: [
    { title: "Ajouter un salarié", steps: ["**Nouveau salarié** : identité, poste, service et responsable.", "Reliez la fiche à son compte CNG pour qu'il demande ses congés et saisisse ses frais."], note: "Le responsable reçoit les demandes de la personne." },
  ] },
  { page: "contracts", title: "Contrats", intro: "Votre contrat et, pour les ressources humaines, ceux de tous.", topics: [
    { title: "Gérer un contrat", steps: ["**Nouveau contrat** : salarié, type, dates et salaire.", "Joignez le fichier. Envoyé en signature électronique, il passe à signé quand tout le monde a signé.", "**Marquer signé** si la signature est sur papier."] },
  ] },
  { page: "leave", title: "Congés", intro: "Demander, valider et voir qui est absent.", topics: [
    { title: "Demander un congé", steps: ["**Demander un congé** : type et dates. CNG compte les jours et retire les jours fériés.", "**Envoyer la demande**. Votre responsable est prévenu, et vous recevez sa réponse."] },
    { title: "Voir les absences de l'équipe", text: "Le calendrier montre qui est absent. Le motif n'est visible que par les personnes qui en ont le droit." },
  ] },
  { page: "time", title: "Temps", intro: "Les heures de la semaine.", topics: [
    { title: "Remplir sa semaine", steps: ["Notez vos heures par jour et, si besoin, par projet.", "**Envoyer pour validation**."], note: "Les heures validées comptent dans le coût des projets." },
  ] },
  { page: "payroll", title: "Paie", intro: "Préparer les éléments pour votre logiciel ou votre cabinet de paie.", topics: [
    { title: "Préparer le mois", steps: ["**Préparer ce mois** réunit salaires, absences et primes.", "Corrigez, puis **Valider les éléments**.", "**Exporter (CSV)** pour votre cabinet. Les bulletins reçus se déposent ensuite sur la même page."], note: "CNG ne calcule pas les cotisations et ne produit pas de bulletin légal." },
  ] },
  { page: "expenses", title: "Notes de frais", intro: "Se faire rembourser.", topics: [
    { title: "Envoyer une dépense", steps: ["**Nouvelle dépense** : date, montant, TVA et photo du reçu.", "**Envoyer pour validation**.", "Vous êtes prévenu quand elle est acceptée, puis remboursée."] },
    { title: "Frais de voiture", text: "**Ajouter un véhicule** une fois, avec sa puissance fiscale. Ensuite, saisissez seulement la distance : CNG applique le barème enregistré par votre entreprise." },
  ] },
  { page: "projects", title: "Projets", intro: "Tâches, temps, budget et marge.", topics: [
    { title: "Lancer un projet", steps: ["**Nouveau projet** : client, équipe, dates et budget.", "**Nouvelle tâche** et **Nouveau jalon** pour organiser le travail."] },
    { title: "Suivre la marge", text: "**Coût et marge** compare le facturé aux achats, aux frais et au temps validé. Une facture ou une dépense entre dans le projet quand vous choisissez ce projet sur sa fiche." },
    { title: "Refaire un projet semblable", text: "**Dupliquer** reprend les tâches, les jalons et l'équipe, et décale les dates." },
  ] },
  { page: "documents", title: "Documents", intro: "Ranger, retrouver, partager et faire signer.", topics: [
    { title: "Ajouter et retrouver un fichier", steps: ["**Ajouter un document**.", "CNG lit son contenu, même sur un scan. La recherche trouve aussi les mots écrits dedans."] },
    { title: "Partager", text: "**Partager** avec un collègue, en lecture ou en modification : il reçoit une notification et le lien. Une personne sans compte reçoit un lien personnel, limité dans le temps et que vous pouvez retirer." },
    { title: "Faire valider ou commenter", text: "**Demander une validation** envoie le document à un collègue, qui répond sur la fiche." },
    { title: "Faire signer un PDF", steps: ["**Faire signer**, puis les signataires et leur ordre.", "Chacun reçoit un lien et un code par e-mail.", "Le fichier signé contient le dossier de preuve."], note: "C'est une signature électronique simple. Certains actes demandent une signature plus forte." },
  ] },
  { page: "approvals", title: "Validations", intro: "Ce que vous devez accepter ou refuser.", topics: [
    { title: "Répondre à une demande", text: "Ouvrez la demande, puis acceptez ou refusez. Un refus demande un motif, que la personne reçoit." },
    { title: "S'absenter", text: "**Prévoir un remplacement** confie vos validations à un collègue entre deux dates. L'historique garde les deux noms." },
  ] },
  { page: "forms", title: "Formulaires", intro: "Les fiches créées par votre entreprise.", topics: [
    { title: "Remplir une fiche", text: "Choisissez le formulaire, puis **Nouvelle fiche**. Si un circuit existe, la fiche part en validation et ne change plus une fois acceptée." },
  ] },
  { page: "agents", title: "Agents IA", intro: "Poser une question sur vos données. Cette page est vide tant que CNG n'a pas activé l'IA.", topics: [
    { title: "Demander à un agent", text: "Écrivez votre question. L'agent ne lit que ce que vous avez le droit de lire, et cite ses sources." },
    { title: "Accepter une proposition", text: "Un agent ne change rien seul. Il propose, et vous choisissez **Approuver** ou **Refuser**. Vérifiez toujours les chiffres importants." },
  ] },
  { page: "team", title: "Équipe", intro: "Qui a accès, et à quoi.", topics: [
    { title: "Inviter une personne", steps: ["**Inviter** : son e-mail et son rôle.", "Limitez le rôle à une société si besoin.", "Elle reçoit un lien pour choisir son mot de passe."] },
    { title: "Retirer un accès", text: "**Suspendre** coupe l'accès tout de suite et garde l'historique." },
  ] },
  { page: "roles", title: "Rôles", intro: "Des groupes de droits à donner aux personnes.", topics: [
    { title: "Créer un rôle", text: "**Nouveau rôle**, puis cochez les droits. Donnez le moins de droits possible : une personne peut avoir plusieurs rôles." },
  ] },
  { page: "entities", title: "Sociétés", intro: "Les sociétés de votre groupe. Chacune a ses factures et ses comptes.", topics: [
    { title: "Ajouter une société", text: "Saisissez son nom et son code, puis remplissez ses informations légales dans **Paramètres de facturation**." },
  ] },
  { page: "circuits", title: "Circuits de validation", intro: "Qui accepte quoi, et dans quel ordre.", topics: [
    { title: "Créer un circuit", steps: ["**Nouveau circuit** : commandes, frais, congés ou formulaires.", "**Ajouter une étape** pour chaque personne ou rôle qui décide.", "Indiquez un montant si l'étape ne sert qu'aux grosses sommes."] },
  ] },
  { page: "smart", title: "Créateur", intro: "Vos propres formulaires, sans programmer.", topics: [
    { title: "Créer un formulaire", steps: ["**Créer à la main**, ou décrivez votre besoin et choisissez **Préparer** si l'IA est activée.", "Ajoutez les champs, puis un circuit si besoin.", "Il apparaît dans la page Formulaires des personnes qui y ont droit."] },
  ] },
  { page: "imports", title: "Importer des données", intro: "Reprendre vos fichiers Excel ou CSV.", topics: [
    { title: "Importer un fichier", steps: ["**Télécharger un modèle**, puis collez-y vos données.", "Chargez le fichier. CNG montre ce qui sera créé, changé ou refusé.", "Confirmez. Rien n'est enregistré avant."] },
  ] },
  { page: "settings", title: "Paramètres de facturation", intro: "À remplir avant la première facture.", topics: [
    { title: "Informations obligatoires", text: "Nom, forme juridique, SIREN, adresse, numéro de TVA et IBAN. Ces informations sont imprimées sur chaque facture. Vérifiez aussi la numérotation : elle ne doit plus changer ensuite." },
  ] },
  { page: "mails", title: "E-mails de facturation", intro: "Les textes envoyés à vos clients.", topics: [
    { title: "Changer un texte", text: "Modifiez l'objet et le message. **Revenir au texte de CNG** remet le texte d'origine. Les relances automatiques s'activent dans la page Réglages." },
  ] },
  { page: "rules", title: "Réglages", intro: "Les règles de votre entreprise.", topics: [
    { title: "Changer une règle", text: "Chaque réglage a son explication. **Rétablir** remet la valeur de CNG." },
    { title: "Récupérer ses données", text: "**Télécharger les données** et **Télécharger les fichiers** donnent une copie complète de ce que votre entreprise a saisi." },
  ] },
  { page: "api", title: "API", intro: "Pour relier CNG à un autre logiciel.", topics: [
    { title: "Créer une clé", steps: ["**Nouvelle clé** : un nom, un rôle et une durée.", "Copiez la clé tout de suite. Elle n'est montrée qu'une fois.", "**Révoquer** la coupe immédiatement."] },
  ] },
  { page: "audit", title: "Journal d'audit", intro: "Qui a fait quoi, et quand.", topics: [
    { title: "Lire le journal", text: "Les événements les plus récents sont en haut. **Afficher plus** remonte dans le temps. Le journal ne peut pas être modifié." },
  ] },
];
