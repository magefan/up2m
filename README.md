# Tool For Installing Magento 2 on the Local Ubuntu Instance

## Requirements
PHP, Composer, MySQL, etc. according to Magento 2 system requirements

## Installation 
```
cd /var/www
wget https://github.com/magefan/up2m/archive/refs/heads/main.zip
unzip main.zip
mv up2m-main/ up2m
rm main.zip
cd up2m
cp conf.cfg_sample conf.cfg
gedit conf.cfg
```
## Usage

```
cd /var/www/up2m
./install.sh 2.4.6-p3
```

By default the instance is named `m2_<version>` (e.g. `m2_246p3`, then `m2_246p3v2`, ...).
To use a custom name (letters, digits and underscores only), pass it as the second argument:

```
./install.sh 2.4.8 my_store
```

The name is used for the database, the web directory (`$WWW_DIR/my_store-root`) and the URL (`http://127.0.0.1/my_store/`).

### Hyvä theme

Add the `--hyva` option to install Magento with the [Hyvä](https://www.hyva.io) theme:

```
./install.sh 2.4.9 --hyva             # instance m2_249_hyva
./install.sh 2.4.9 my_store --hyva    # instance my_store
```

The code is prepared once in `source/<version>-hyva`: a copy of `source/<version>` plus the Hyvä default theme and the Luma checkout fallback, installed from the public Hyvä GitHub repositories (no license key needed). Hyvä requires Magento 2.4.4-p9, 2.4.5-p8, 2.4.6-p7, 2.4.7-p1 or higher.

### Store views

| Name      | Code      | Theme | Installed      |
|-----------|-----------|-------|----------------|
| English   | `default` | Luma  | always         |
| Ukrainian | `uk`      | Luma  | always         |
| German    | `de`      | Hyvä  | only with Hyvä |
| French    | `fr`      | Hyvä  | only with Hyvä |

To open a store view directly, add its code to the URL: `http://127.0.0.1/my_store/?___store=de`.

### Snapshots

The first installation of a version does the full Magento install (setup:install, sample data, setup:upgrade, store views) and then saves a snapshot to `snapshots/<version>/`, or `snapshots/<version>-hyva/` for Hyvä (`files/` + `db.sql.gz`, static/generated files, caches, `var/log` and `var/composer_home` removed).
Next installations of the same version restore that snapshot instead: copy files, import DB, update `env.php`, base URL and search index prefix, reindex search. Delete the snapshot directory to force a fresh install. Snapshots made by an older version of the script (without the store views) are detected and rebuilt automatically.

## Removing an instance

```
./remove.sh test2        # asks for confirmation
./remove.sh test2 -y     # no confirmation
```

Removes `$WWW_DIR/test2` (symlink), `$WWW_DIR/test2-root`, the instance database (name taken from `app/etc/env.php`) and its own search indices. Indices with the shared default prefix `magento2` are never touched.
