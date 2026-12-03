# 🛠️ Features et scripts disponibles

Documentation complète de tous les scripts et outils inclus dans ce projet.

## 📦 Installation des composants

Le script `install.sh` propose l'installation de ces composants:

### Core Tools

| Outil | Description | Installation |
|-------|-------------|--------------|
| **Git** | Gestionnaire de versions | ✅ Automatique |
| **Zsh** | Shell interactif | ✅ Automatique |
| **Tmux** | Multiplexeur terminal | ✅ Automatique |
| **Stow** | Gestionnaire de symlinks | ✅ Automatique |
| **jq** | Parseur JSON CLI | ✅ Automatique |
| **yq** | Parseur YAML CLI | ✅ Automatique |
| **Make** | Build automator | ✅ Automatique |
| **Task** | Runner/orchestrator | ✅ Automatique |

### Optional Components

| Composant | Description | Usage |
|-----------|-------------|-------|
| **Fira Code Nerd Font** | Police avec icons/emojis | Font améliorée |
| **Tabby Terminal** | Terminal moderne graphique | Alternative à terminal natif |
| **NVM** | Node.js version manager | Multi-version Node |
| **Oh-My-Zsh** | Framework Zsh avancé | Themes/plugins Zsh |
| **Starship** | Prompt moderne en Rust | Shell prompt |
| **Docker** | Containérisation | Applications conteneurisées |
| **DBeaver** | Gestion bases de données | Interface GUI BD |
| **PostgreSQL CLI** | Utilitaires PostgreSQL | Connexion serveurs PG |
| **FFmpeg** | Conversion média | Audio/vidéo |
| **ImageMagick** | Traitement images | Images CLI |
| **mkcert** | Certificats HTTPS locaux | Dev HTTPS local |
| **Scalingo CLI** | Déploiement Scalingo | Déploiement PaaS |
| **Ollama** | LLM auto-hébergé | Local LLM inference |

---

## 🔧 Scripts disponibles

Tous les scripts sont dans: `$DOTFILES/shared/bin`

Une fois installés, ils sont accessibles de n'importe où (ajoutés au `$PATH`).

### Git Worktree Utilities

Gérez les branches isolées avec les commandes `wt`. Les chemins des worktrees
existants viennent du registre Git : les worktrees déplacés, externes ou déjà
rangés dans l'ancien dossier `.worktrees/` restent utilisables et ne sont pas
déplacés automatiquement.

#### Créer une worktree

```bash
wt create feature/auth
wt create bugfix/parser --no-install
```

Une branche locale est réutilisée; une branche d'`origin` devient une branche de
suivi; sinon, une nouvelle branche est créée depuis le `HEAD` du checkout où la
commande est lancée. Il n'y a pas d'argument positionnel `[base]`.

Les nouvelles worktrees sont créées à côté du checkout primaire, dans
`<nom-du-projet>.worktrees/`. Leur nom lisible comprend un hash de la branche,
ce qui distingue par exemple `feature/auth` de `feature-auth` :

```text
/code/project/                       checkout primaire
/code/project.worktrees/
└── feature-auth--<8-caractères-hex>/
```

Options utiles : `--no-install` saute l'installation des dépendances;
`--no-port-offset` garde les valeurs des `.env` copiés; `--code` ouvre la
worktree dans VS Code après sa configuration réussie et `--reuse-window`
réutilise une fenêtre (requiert `--code`).

Pour changer le répertoire du shell appelant, capturez le chemin avec `--cd` :

```bash
dir=$(wt-create feature/auth --no-install --cd) && cd "$dir"
dir=$(wt switch feature/auth --cd) && cd "$dir"
```

En mode `--cd`, seul le chemin réussi est écrit sur stdout. Si l'ouverture VS
Code échoue après création, la worktree reste enregistrée, la commande échoue
et aucun chemin de succès n'est émis.

#### Ouvrir dans VS Code

```bash
wt open                         # checkout courant
wt open feature/auth            # nouvelle fenêtre
wt open feature/auth --reuse-window
wt create feature/auth --code
wt create feature/auth --code --reuse-window
```

`wt open` ne lance pas de sélecteur interactif : indiquez une branche enregistrée
ou omettez-la pour ouvrir le checkout courant. Une commande `code` absente, une
branche inconnue ou un échec de l'éditeur produit un code de sortie non nul.

#### Lister, inspecter et gérer

```bash
wt list
wt status
wt status feature/auth
wt info feature/auth
wt diff feature/auth
wt merge feature/auth
wt merge feature/auth --no-ff
wt merge feature/auth --squash
wt remove feature/auth
wt clean
```

`wt merge` cible la branche par défaut depuis le checkout primaire et refuse
d'agir si ce checkout est sale ou si la worktree cible est verrouillée. `wt
remove` protège le checkout appelant et le checkout primaire; `--force` permet
de retirer une branche non fusionnée. `wt info` affiche également le slot de
ports (`0 (primary)`, son numéro, ou `none` pour une ancienne worktree).

#### Travail en parallèle (devs et agents)

- Gardez le checkout primaire propre sur la branche par défaut.
- Une tâche = une branche = une worktree = une session d'agent ou une fenêtre VS
  Code. Pour les agents, préfixez les branches avec `agent/<task>` et démarrez
  chaque agent depuis le répertoire de sa worktree.
- Chaque worktree créée par `wt-create` reçoit un slot (`1`, `2`, …), stable
  tant qu'elle existe; le plus petit numéro libéré est réutilisé. L'offset vaut
  `slot × WT_PORT_STEP` (`WT_PORT_STEP` vaut `100` par défaut). Seuls les
  fichiers `.env` copiés depuis `.env.example` sont modifiés; les `.env` déjà
  présents ne le sont pas. Utilisez `--no-port-offset` pour désactiver cette
  réécriture.
- Les ports Compose doivent utiliser des variables d'environnement, par
  exemple `"${DB_PORT:-5432}:5432"`, afin que chaque worktree puisse fournir son
  port décalé.

Les anciens scripts autonomes de worktree ne sont pas l'interface de gestion
des nouveaux chemins externes; utilisez les commandes `wt`.

### Git Utilities

#### `git-status-all`
Affiche le status de tous les repos git du dossier courant.

```bash
cd ~/projects
git-status-all

# Output:
# project1:  [Clean] no changes
# project2:  [Dirty] 5 modified
# api:       [Clean] up-to-date
```

Utile pour vérifier rapidement l'état de tous vos projets.

### System Utilities

#### `check-port <port>`
Vérifie si un port est libre ou utilisé.

```bash
check-port 3000
# Output: Port 3000 is in use by process 1234

check-port 8080
# Output: Port 8080 is free
```

Utile avant de lancer un serveur.

#### `sysinfo`
Affiche les infos système (CPU, RAM, disque, etc).

```bash
sysinfo

# Output:
# System Information
# CPU: Intel Core i7-9700K (8 cores)
# RAM: 32 GB
# Disk: 500 GB (usage: 65%)
# Uptime: 5 days, 3 hours
# OS: Ubuntu 22.04 LTS
```

### File Operations

#### `backup <source> [destination]`
Crée un backup avec timestamp.

```bash
# Backup dans ~/.backups
backup ~/projects/my-app
# ~/.backups/my-app_2026-04-07_14h30m15s.tar.gz

# Backup vers destination spécifique
backup ~/projects/my-app /external/backups
# /external/backups/my-app_2026-04-07_14h30m15s.tar.gz
```

#### `note <name>`
Crée/édite une note rapide.

```bash
note meeting-2026-04-07
# Ouvre ~/notes/meeting-2026-04-07.md dans votre éditeur

note ideas
# Ouvre ~/notes/ideas.md
```

Les notes sont stockées dans `~/notes/` et gitignored.

---

## 📚 Library Scripts

### `_wt-lib.sh`
Library interne pour les scripts git worktree. Charge automatiquement les dépendances.

Ne pas exécuter directement - sourced par les autres scripts.

---

## 🔌 Functions réutilisables

Dans `$DOTFILES/shared/.functions`, fonctions disponibles partout:

```bash
# Navigation rapide
up              # Remonte n répertoires (ou 1)
up 3            # Remonte 3 niveaux ../../..

# Paths
realpath <file>     # Chemin absolu réel
pathappend <dir>    # Ajoute au PATH

# Files
extract <archive>   # Extrait n'importe quel format
trash <file>        # Déplace à la corbeille
mkcd <dir>          # Crée + entre dans le répertoire

# Git
gitme              # Montre git config courant
gitlean            # Nettoie branches locales supprimées
```

---

## 🎯 Aliases pratiques

Dans `$DOTFILES/shared/.aliases`:

### Navigation
```bash
ll              # ls -lhA
la              # ls -A
l               # ls -lh
cd-             # Répertoire précédent
...             # ../..
....            # ../../..
```

### Git
```bash
gs              # git status
ga              # git add
gc              # git commit
gp              # git push
gl              # git log
```

### Development
```bash
py              # python
venv            # Crée/active virtualenv
npmstart        # npm start
npm-check       # Ouiseleur npm updates
```

### System
```bash
reload          # Recharge ~/.zshrc
update          # Mets à jour APT
dfh             # df -h
ps-mem          # Processus par usage mémoire
```

### Editor
```bash
edit-aliases    # Edit ~/.aliases
edit-exports    # Edit ~/.exports
edit-functions  # Edit ~/.functions
```

---

## 🌍 Variables d'environnement

Après sourcing `.exports`:

### Paths
```bash
$DOTFILES       # Racine du projet
$HOME           # Répertoire utilisateur
$PATH           # Ajouté: $DOTFILES/shared/bin
$GOPATH         # Go workspace
```

### Development
```bash
$EDITOR         # vim (par défaut)
$PAGER          # less (par défaut)
$PYTHONDONTWRITEBYTECODE=1       # No .pyc files
$DOCKER_BUILDKIT=1                # BuildKit mode
```

### History
```bash
$HISTSIZE=10000
$HISTFILESIZE=20000
$HISTTIMEFORMAT='%F %T '        # Timestamps
```

---

## 🔐 Configuration multi-compte Git

Prendre en charge plusieurs comptes Git (GitHub, GitLab, etc).

### Setup

Files:
- `~/.gitconfig` - Config globale (maintenante par le repo)
- `~/.gitconfig-github` - Inclus depuis ~/.gitconfig
- `~/.gitconfig-gitlab` - Inclus depuis ~/.gitconfig

```bash
# Durant installation, le script demande:
# Nom Git: Votre Nom
# Email Git: votre@email.com

# Il configure ~/.gitconfig-github automatiquement
```

### Utilisation

```bash
# Pour un projet GitHub
cd ~/my-github-project
git config user.email your-github@email.com

# Pour un projet GitLab
cd ~/my-gitlab-project
git config user.email your-gitlab@email.com

# Vérifier
git config user.email
```

---

## 🐚 Customisation

### Ajouter vos propres scripts

Créez-les dans `$DOTFILES/shared/bin`:

```bash
cat > $DOTFILES/shared/bin/my-script << 'EOF'
#!/bin/bash
# My custom script
echo "Hello from my-script"
EOF

chmod +x $DOTFILES/shared/bin/my-script

# Utiliser
my-script
```

### Ajouter vos aliases

Editez `$DOTFILES/shared/.aliases`:

```bash
vim $DOTFILES/shared/.aliases

# Ajouter
alias myalias='echo "Mon alias"'

# Recharger
source ~/.zshrc
```

### Ajouter vos functions

Même chose pour `$DOTFILES/shared/.functions`:

```bash
vim $DOTFILES/shared/.functions

my-function() {
    echo "Ma fonction"
}

source ~/.zshrc
```

---

## 📝 Fichiers de configuration

Tous les fichiers de configuration sont décrits dans [README.md](README.md#-fichiers-clés-expliqués).

---

## 🐛 Troubleshooting

### Script not found
```bash
# Vérifier qu'il est dans le PATH
echo $PATH
which wt-create

# Recharger si nécessaire
source ~/.zshrc
```

### Permission denied
```bash
# Vérifier les permissions
ls -la $DOTFILES/shared/bin/wt-create

# Corriger si nécessaire
chmod +x $DOTFILES/shared/bin/wt-*
chmod +x $DOTFILES/shared/bin/git-*
```

### Script fails silently
```bash
# Exécuter avec debug
bash -x $DOTFILES/shared/bin/mon-script
```

---

## 📞 Contribution

Vous avez un script utile? Créez une PR!

**Format requis:**
- Shebang: `#!/bin/bash`
- Exécutable: `chmod +x`
- Documentation en commentaire
- Gestion erreurs
- Support dry-run si applicable
