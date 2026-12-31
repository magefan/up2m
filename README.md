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

### Snapshots

The first installation of a version does the full Magento install (setup:install, sample data, setup:upgrade) and then saves a snapshot to `snapshots/<version>/` (`files/` + `db.sql.gz`, static/generated files, caches, `var/log` and `var/composer_home` removed).
Next installations of the same version restore that snapshot instead: copy files, import DB, update `env.php`, base URL and search index prefix, reindex search. Delete `snapshots/<version>` to force a fresh install.

## Removing an instance

```
./remove.sh test2        # asks for confirmation
./remove.sh test2 -y     # no confirmation
```

Removes `$WWW_DIR/test2` (symlink), `$WWW_DIR/test2-root`, the instance database (name taken from `app/etc/env.php`) and its own search indices. Indices with the shared default prefix `magento2` are never touched.
