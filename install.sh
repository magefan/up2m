#!/bin/bash
set -o pipefail

if [ -z "$1" ]
then
    echo -e "Magento version is missing. Try to run:\n $0 2.4.8 [custom_instance_name]";
    exit;
fi

cd "$(dirname "$0")" || exit 1

echo "Reading config..." >&2
source conf.cfg;

VERSION="$1"
MAGENTO_SOURCE_CODE="source/${VERSION}"
SNAPSHOT_DIR="snapshots/${VERSION}"
DB_PREFIX="mym2"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

mysql_cmd() {
    mysql -u "$DB_USER" -p"$DB_PASSWORD" "$@" 2> >(grep -v "Using a password" >&2)
}

db_exists() {
    [ -n "$(mysql_cmd -N -e "SELECT 1 FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$1'")" ]
}

instance_exists() {
    [ -e "${WWW_DIR}/$1-root" ] || [ -e "${WWW_DIR}/$1" ] || db_exists "$1"
}


# ---------------------------------------------------------------------------
# Instance name (used as DB name, web dir and URL path)
# ---------------------------------------------------------------------------
VERSION_WITHOUT_DOTS=$(echo "$VERSION" | tr -d '.-')

if [ -n "$2" ]; then
    DB_NAME="$2"
    if [[ ! "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
        die "Invalid instance name '${DB_NAME}'. Use only letters, digits and underscores."
    fi
    if instance_exists "$DB_NAME"; then
        die "Instance '${DB_NAME}' already exists (directory in ${WWW_DIR} or database). Choose another name."
    fi
else
    DB_NAME="m2_${VERSION_WITHOUT_DOTS}"
    if instance_exists "$DB_NAME"; then
        version_suffix=2
        while instance_exists "m2_${VERSION_WITHOUT_DOTS}v${version_suffix}"; do
            ((version_suffix++))
        done
        DB_NAME="m2_${VERSION_WITHOUT_DOTS}v${version_suffix}"
    fi
fi

ROOT_DIR="${WWW_DIR}/${DB_NAME}-root"
BASE_URL="http://127.0.0.1/${DB_NAME}/"
echo "Instance: ${DB_NAME} (${ROOT_DIR})" >&2


# ---------------------------------------------------------------------------
# Restore from snapshot (fast path)
# ---------------------------------------------------------------------------
if [ -d "${SNAPSHOT_DIR}/files" ] && [ -f "${SNAPSHOT_DIR}/db.sql.gz" ]; then
    echo "Snapshot for ${VERSION} found, restoring from ${SNAPSHOT_DIR}..." >&2

    echo "Copying Magento 2 files..." >&2
    cp -a "${SNAPSHOT_DIR}/files" "${ROOT_DIR}" || die "Failed to copy files"
    cp auth.json "${ROOT_DIR}/auth.json"

    echo "Creating database and importing dump..." >&2
    mysql_cmd -e "CREATE DATABASE \`${DB_NAME}\`" || die "Failed to create database ${DB_NAME}"
    gunzip -c "${SNAPSHOT_DIR}/db.sql.gz" | mysql_cmd "${DB_NAME}" || die "Failed to import database"

    echo "Updating app/etc/env.php..." >&2
    php -r '
        $file = $argv[1];
        $env = include $file;
        $env["db"]["connection"]["default"]["dbname"] = $argv[2];
        file_put_contents($file, "<?php\nreturn " . var_export($env, true) . ";\n");
    ' "${ROOT_DIR}/app/etc/env.php" "${DB_NAME}" || die "Failed to update env.php"

    echo "Updating base URL and search index prefix..." >&2
    SEARCH_ENGINE=$(mysql_cmd -N "${DB_NAME}" -e "SELECT value FROM ${DB_PREFIX}core_config_data WHERE path='catalog/search/engine' AND scope='default' LIMIT 1")
    SEARCH_ENGINE=${SEARCH_ENGINE:-opensearch}
    mysql_cmd "${DB_NAME}" -e "
        UPDATE ${DB_PREFIX}core_config_data SET value='${BASE_URL}'
            WHERE path IN ('web/unsecure/base_url', 'web/secure/base_url');
        INSERT INTO ${DB_PREFIX}core_config_data (scope, scope_id, path, value)
            VALUES ('default', 0, 'catalog/search/${SEARCH_ENGINE}_index_prefix', '${DB_NAME}')
            ON DUPLICATE KEY UPDATE value='${DB_NAME}';
    " || die "Failed to update config"

    ln -s "${ROOT_DIR}/pub/" "${WWW_DIR}/${DB_NAME}"

    php "${ROOT_DIR}/bin/magento" cache:flush
    php "${ROOT_DIR}/bin/magento" indexer:reindex catalogsearch_fulltext

    echo "Done: ${BASE_URL}" >&2
    exit
fi


# ---------------------------------------------------------------------------
# Fresh installation
# ---------------------------------------------------------------------------
if [ ! -d "$MAGENTO_SOURCE_CODE" ]; then
    echo "Downloading Magento ${VERSION} ..."

    if [ ! -d "source" ]; then
        mkdir source
    fi

    if [ ! -f "~/.config/composer/auth.json" ]; then
        # Copy the source file to the destination directory
        cp auth.json ~/.config/composer/auth.json
        echo "Copy auth.json to ~/.config/composer/auth.json"
    fi

    cd source
    composer create-project --repository-url=https://repo.magento.com/ magento/project-community-edition "$VERSION" "$VERSION"
    cd ..
fi


echo "Creating Magento 2 web directory (${ROOT_DIR})..." >&2
mkdir "${ROOT_DIR}" || die "Failed to create ${ROOT_DIR}"
echo "Copying Magento 2 files..." >&2
cp -r $MAGENTO_SOURCE_CODE/* "${ROOT_DIR}"

cp auth.json "${ROOT_DIR}/auth.json"

echo "Creating new database..." >&2
echo ${DB_NAME}
mysql_cmd -e "CREATE DATABASE \`${DB_NAME}\`" || die "Failed to create database ${DB_NAME}"


echo "Installing Magento 2..." >&2
#php ${ROOT_DIR}/bin/magento setup:install --admin-firstname=root --admin-lastname=root --admin-email=root@test.com --admin-user=root --admin-password=root123 --db-password=$DB_PASSWORD --db-host=localhost --db-name=${DB_NAME} --db-user=$DB_USER --base-url="${BASE_URL}" --backend-frontname=admin --db-prefix=${DB_PREFIX} --elasticsearch-host=127.0.0.1
php "${ROOT_DIR}/bin/magento" setup:install --admin-firstname=root --admin-lastname=root --admin-email=root@test.com --admin-user=root --admin-password=root123 --db-password=$DB_PASSWORD --db-host=localhost --db-name=${DB_NAME} --db-user=$DB_USER --base-url="${BASE_URL}" --backend-frontname=admin --db-prefix=${DB_PREFIX} \
    || die "setup:install failed"

ln -s "${ROOT_DIR}/pub/" "${WWW_DIR}/${DB_NAME}"


php "${ROOT_DIR}/bin/magento" sampledata:deploy || die "sampledata:deploy failed"

php "${ROOT_DIR}/bin/magento" setup:upgrade || die "setup:upgrade failed"
php "${ROOT_DIR}/bin/magento" deploy:mode:set developer || die "deploy:mode:set failed"

echo "Disabling 2FA modules..." >&2
TFA_MODULES=""
for module in Magento_AdminAdobeImsTwoFactorAuth Magento_TwoFactorAuth; do
    grep -q "'${module}' =>" "${ROOT_DIR}/app/etc/config.php" && TFA_MODULES="${TFA_MODULES} ${module}"
done
if [ -n "${TFA_MODULES}" ]; then
    php "${ROOT_DIR}/bin/magento" module:disable ${TFA_MODULES} || die "Failed to disable 2FA modules"
fi

php "${ROOT_DIR}/bin/magento" cache:flush || die "cache:flush failed"

# ---------------------------------------------------------------------------
# Create snapshot for future installations of this version
# ---------------------------------------------------------------------------
echo "Creating snapshot ${SNAPSHOT_DIR}..." >&2
SNAPSHOT_TMP="snapshots/.tmp-${VERSION}-$$"
rm -rf "${SNAPSHOT_TMP}"
mkdir -p "${SNAPSHOT_TMP}"

if cp -a "${ROOT_DIR}" "${SNAPSHOT_TMP}/files" \
    && ( cd "${SNAPSHOT_TMP}/files" && rm -rf \
        var/view_preprocessed \
        var/cache \
        var/page_cache \
        var/log \
        var/composer_home \
        generated/code \
        generated/metadata \
        pub/static/_cache \
        pub/static/deployed_version.txt \
        pub/static/frontend \
        pub/static/adminhtml \
        pub/static/_requirejs ) \
    && mysqldump -u "$DB_USER" -p"$DB_PASSWORD" --single-transaction --routines --triggers --no-tablespaces "${DB_NAME}" 2> >(grep -v "Using a password" >&2) \
        | gzip > "${SNAPSHOT_TMP}/db.sql.gz"
then
    rm -rf "${SNAPSHOT_DIR}"
    mv "${SNAPSHOT_TMP}" "${SNAPSHOT_DIR}"
    echo "Snapshot saved to ${SNAPSHOT_DIR}" >&2
else
    rm -rf "${SNAPSHOT_TMP}"
    echo "WARNING: failed to create snapshot, the instance itself is installed" >&2
fi

echo "Done: ${BASE_URL}" >&2
exit
