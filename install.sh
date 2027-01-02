#!/bin/bash
set -o pipefail

if [ -z "$1" ]
then
    echo -e "Magento version is missing. Try to run:\n $0 2.4.8 [custom_instance_name] [--hyva]";
    exit;
fi

cd "$(dirname "$0")" || exit 1

echo "Reading config..." >&2
source conf.cfg;

VERSION="$1"
DB_PREFIX="mym2"
# Increase when the prepared content changes, so that older snapshots are rebuilt
SNAPSHOT_FORMAT=2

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

# Own index prefix, so that instances do not overwrite search indices of each other
set_search_index_prefix() {
    local engine
    engine=$(mysql_cmd -N "${DB_NAME}" -e "SELECT value FROM ${DB_PREFIX}core_config_data WHERE path='catalog/search/engine' AND scope='default' LIMIT 1")
    engine=${engine:-opensearch}
    mysql_cmd "${DB_NAME}" -e "
        INSERT INTO ${DB_PREFIX}core_config_data (scope, scope_id, path, value)
            VALUES ('default', 0, 'catalog/search/${engine}_index_prefix', '${DB_NAME}')
            ON DUPLICATE KEY UPDATE value='${DB_NAME}';
    "
}

# Download clean Magento to source/<version>
prepare_magento_source() {
    local source_dir="source/${VERSION}"
    [ -d "${source_dir}" ] && return

    echo "Downloading Magento ${VERSION} ..."
    mkdir -p source

    if [ ! -f ~/.config/composer/auth.json ]; then
        mkdir -p ~/.config/composer
        cp auth.json ~/.config/composer/auth.json
        echo "Copy auth.json to ~/.config/composer/auth.json"
    fi

    composer create-project --repository-url=https://repo.magento.com/ magento/project-community-edition "${source_dir}" "$VERSION" \
        || die "Failed to download Magento ${VERSION}. Delete ${source_dir} before the next try."
}

# Create source/<version>-hyva: clean Magento + Hyva theme from GitHub (no license key needed)
prepare_hyva_source() {
    local source_dir="source/${VERSION}-hyva"
    local tmp_dir="source/.tmp-${VERSION}-hyva-$$"
    local package
    [ -d "${source_dir}" ] && return

    prepare_magento_source
    [ -f "source/${VERSION}/vendor/autoload.php" ] \
        || die "source/${VERSION} is incomplete. Delete it and try again."

    echo "Adding Hyva theme to Magento ${VERSION} ..."
    if cp -a "source/${VERSION}" "${tmp_dir}" \
        && cp auth.json "${tmp_dir}/auth.json" \
        && (
            cd "${tmp_dir}" || exit 1
            for package in "${HYVA_PACKAGES[@]}"; do
                composer config "repositories.hyva-themes/${package}" git "https://github.com/hyva-themes/${package}.git" || exit 1
            done
            composer require --no-interaction hyva-themes/magento2-default-theme hyva-themes/magento2-luma-checkout
        ) \
        && rm -f "${tmp_dir}/auth.json"
    then
        mv "${tmp_dir}" "${source_dir}" || die "Failed to create ${source_dir}"
    else
        rm -rf "${tmp_dir}"
        die "Failed to add Hyva theme to Magento ${VERSION}"
    fi
}


# ---------------------------------------------------------------------------
# Arguments: <version> [instance_name] [--hyva]
# ---------------------------------------------------------------------------
INSTANCE_NAME=""
HYVA=""
for arg in "${@:2}"; do
    case "$arg" in
        --hyva) HYVA="hyva" ;;
        -*) die "Unknown option '${arg}'" ;;
        "") ;;
        *)
            [ -z "$INSTANCE_NAME" ] || die "Unexpected argument '${arg}'"
            INSTANCE_NAME="$arg"
            ;;
    esac
done

# Hyva packages and their dependencies that are available only from GitHub
HYVA_PACKAGES=(
    magento2-theme-module
    magento2-default-theme
    magento2-base-layout-reset
    magento2-compat-module-fallback
    magento2-mollie-theme-bundle
    magento2-luma-checkout
    magento2-theme-fallback
    magento2-order-cancellation-webapi
    magento2-email-module
)

# Installations with and without Hyva have separate sources and snapshots
EDITION="${VERSION}${HYVA:+-hyva}"
MAGENTO_SOURCE_CODE="source/${EDITION}"
SNAPSHOT_DIR="snapshots/${EDITION}"


# ---------------------------------------------------------------------------
# Instance name (used as DB name, web dir and URL path)
# ---------------------------------------------------------------------------
VERSION_WITHOUT_DOTS=$(echo "$VERSION" | tr -d '.-')

if [ -n "$INSTANCE_NAME" ]; then
    DB_NAME="$INSTANCE_NAME"
    if [[ ! "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
        die "Invalid instance name '${DB_NAME}'. Use only letters, digits and underscores."
    fi
    if instance_exists "$DB_NAME"; then
        die "Instance '${DB_NAME}' already exists (directory in ${WWW_DIR} or database). Choose another name."
    fi
else
    DEFAULT_NAME="m2_${VERSION_WITHOUT_DOTS}${HYVA:+_hyva}"
    DB_NAME="$DEFAULT_NAME"
    if instance_exists "$DB_NAME"; then
        version_suffix=2
        while instance_exists "${DEFAULT_NAME}v${version_suffix}"; do
            ((version_suffix++))
        done
        DB_NAME="${DEFAULT_NAME}v${version_suffix}"
    fi
fi

ROOT_DIR="${WWW_DIR}/${DB_NAME}-root"
BASE_URL="http://127.0.0.1/${DB_NAME}/"
echo "Instance: ${DB_NAME} (${ROOT_DIR})" >&2


# ---------------------------------------------------------------------------
# Restore from snapshot (fast path)
# ---------------------------------------------------------------------------
if [ -d "${SNAPSHOT_DIR}" ] && [ "$(cat "${SNAPSHOT_DIR}/format" 2>/dev/null)" != "$SNAPSHOT_FORMAT" ]; then
    echo "Snapshot ${SNAPSHOT_DIR} is outdated, it will be replaced after a fresh installation" >&2
elif [ -d "${SNAPSHOT_DIR}/files" ] && [ -f "${SNAPSHOT_DIR}/db.sql.gz" ]; then
    echo "Snapshot for ${EDITION} found, restoring from ${SNAPSHOT_DIR}..." >&2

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
    mysql_cmd "${DB_NAME}" -e "
        UPDATE ${DB_PREFIX}core_config_data SET value='${BASE_URL}'
            WHERE path IN ('web/unsecure/base_url', 'web/secure/base_url');
    " || die "Failed to update config"
    set_search_index_prefix || die "Failed to set search index prefix"

    ln -s "${ROOT_DIR}/pub/" "${WWW_DIR}/${DB_NAME}"

    php "${ROOT_DIR}/bin/magento" cache:flush
    php "${ROOT_DIR}/bin/magento" indexer:reindex catalogsearch_fulltext

    echo "Done: ${BASE_URL}" >&2
    exit
fi


# ---------------------------------------------------------------------------
# Fresh installation
# ---------------------------------------------------------------------------
if [ -n "$HYVA" ]; then
    prepare_hyva_source
else
    prepare_magento_source
fi


echo "Creating Magento 2 web directory (${ROOT_DIR})..." >&2
mkdir "${ROOT_DIR}" || die "Failed to create ${ROOT_DIR}"
echo "Copying Magento 2 files..." >&2
cp -r $MAGENTO_SOURCE_CODE/* "${ROOT_DIR}"

cp auth.json "${ROOT_DIR}/auth.json"

echo "Creating new database..." >&2
echo ${DB_NAME}
mysql_cmd -e "CREATE DATABASE \`${DB_NAME}\`" || die "Failed to create database ${DB_NAME}"


# The index prefix must be set already here: setup:install reindexes search and
# would overwrite indices of other instances that use the default "magento2" prefix
SEARCH_OPTIONS=()
for option in elasticsearch-index-prefix opensearch-index-prefix; do
    grep -qs "'${option}'" "${ROOT_DIR}/setup/src/Magento/Setup/Model/SearchConfigOptionsList.php" \
        && SEARCH_OPTIONS+=("--${option}=${DB_NAME}")
done

echo "Installing Magento 2..." >&2
#php ${ROOT_DIR}/bin/magento setup:install --admin-firstname=root --admin-lastname=root --admin-email=root@test.com --admin-user=root --admin-password=root123 --db-password=$DB_PASSWORD --db-host=localhost --db-name=${DB_NAME} --db-user=$DB_USER --base-url="${BASE_URL}" --backend-frontname=admin --db-prefix=${DB_PREFIX} --elasticsearch-host=127.0.0.1
php "${ROOT_DIR}/bin/magento" setup:install --admin-firstname=root --admin-lastname=root --admin-email=root@test.com --admin-user=root --admin-password=root123 --db-password=$DB_PASSWORD --db-host=localhost --db-name=${DB_NAME} --db-user=$DB_USER --base-url="${BASE_URL}" --backend-frontname=admin --db-prefix=${DB_PREFIX} "${SEARCH_OPTIONS[@]}" \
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

echo "Preparing store views..." >&2
php setup-stores.php "${ROOT_DIR}" ${HYVA} || die "Failed to prepare store views"

php "${ROOT_DIR}/bin/magento" indexer:reindex || die "indexer:reindex failed"
php "${ROOT_DIR}/bin/magento" cache:flush || die "cache:flush failed"

# ---------------------------------------------------------------------------
# Create snapshot for future installations of this version (separate for Hyva)
# ---------------------------------------------------------------------------
echo "Creating snapshot ${SNAPSHOT_DIR}..." >&2
SNAPSHOT_TMP="snapshots/.tmp-${EDITION}-$$"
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
        pub/static/_requirejs \
        && chmod -R g+rwX . ) \
    && mysqldump -u "$DB_USER" -p"$DB_PASSWORD" --single-transaction --routines --triggers --no-tablespaces "${DB_NAME}" 2> >(grep -v "Using a password" >&2) \
        | gzip > "${SNAPSHOT_TMP}/db.sql.gz" \
    && echo "$SNAPSHOT_FORMAT" > "${SNAPSHOT_TMP}/format"
then
    SNAPSHOT_OLD="snapshots/.old-${EDITION}-$$"
    if [ -d "${SNAPSHOT_DIR}" ]; then
        mv "${SNAPSHOT_DIR}" "${SNAPSHOT_OLD}" || die "Failed to replace ${SNAPSHOT_DIR}, the new snapshot is in ${SNAPSHOT_TMP}"
    fi
    mv "${SNAPSHOT_TMP}" "${SNAPSHOT_DIR}" || die "Failed to save ${SNAPSHOT_DIR}"
    echo "Snapshot saved to ${SNAPSHOT_DIR}" >&2
    rm -rf "${SNAPSHOT_OLD}" 2>/dev/null \
        || echo "WARNING: failed to remove the old snapshot completely, delete ${SNAPSHOT_OLD} manually" >&2
else
    rm -rf "${SNAPSHOT_TMP}"
    echo "WARNING: failed to create snapshot, the instance itself is installed" >&2
fi

echo "Done: ${BASE_URL}" >&2
exit
