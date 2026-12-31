#!/bin/bash
# Remove a Magento 2 instance created by install.sh:
#   web directory, pub symlink, database and its own OpenSearch indices.
#
# Usage: ./remove.sh <instance_name> [-y]

if [ -z "$1" ]
then
    echo -e "Instance name is missing. Try to run:\n $0 test2 [-y]";
    exit 1;
fi

cd "$(dirname "$0")" || exit 1
source conf.cfg;

NAME="$1"
DB_PREFIX="mym2"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

mysql_cmd() {
    mysql -u "$DB_USER" -p"$DB_PASSWORD" "$@" 2> >(grep -v "Using a password" >&2)
}

if [[ ! "$NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
    die "Invalid instance name '${NAME}'."
fi

ROOT_DIR="${WWW_DIR}/${NAME}-root"
LINK="${WWW_DIR}/${NAME}"
ENV_FILE="${ROOT_DIR}/app/etc/env.php"

# Database name: take it from env.php when possible, otherwise use the instance name
DB_NAME=""
if [ -f "$ENV_FILE" ]; then
    DB_NAME=$(php -r '$e = include $argv[1]; echo $e["db"]["connection"]["default"]["dbname"] ?? "";' "$ENV_FILE")
    DB_PREFIX=$(php -r '$e = include $argv[1]; echo $e["db"]["table_prefix"] ?? "";' "$ENV_FILE")
fi
DB_NAME=${DB_NAME:-$NAME}
if [ -z "$(mysql_cmd -N -e "SELECT 1 FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='${DB_NAME}'")" ]; then
    DB_NAME=""
fi

# Search indices: only when the instance has its own index prefix (never the shared default "magento2")
INDEX_PREFIX=""
SEARCH_HOST="localhost:9200"
if [ -n "$DB_NAME" ]; then
    INDEX_PREFIX=$(mysql_cmd -N "$DB_NAME" -e "SELECT value FROM ${DB_PREFIX}core_config_data WHERE path LIKE 'catalog/search/%_index_prefix' AND scope='default' LIMIT 1" 2>/dev/null)
    if [ "$INDEX_PREFIX" = "magento2" ]; then
        INDEX_PREFIX=""
    fi
fi

if [ ! -d "$ROOT_DIR" ] && [ ! -L "$LINK" ] && [ -z "$DB_NAME" ]; then
    die "Instance '${NAME}' not found in ${WWW_DIR} and no database '${NAME}'."
fi

echo "The following will be removed:"
[ -L "$LINK" ] && echo "  symlink:    ${LINK}"
[ -d "$ROOT_DIR" ] && echo "  directory:  ${ROOT_DIR}"
[ -n "$DB_NAME" ] && echo "  database:   ${DB_NAME}"
[ -n "$INDEX_PREFIX" ] && echo "  indices:    ${INDEX_PREFIX}_* (${SEARCH_HOST})"

if [ "$2" != "-y" ]; then
    read -r -p "Continue? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 1; }
fi

if [ -L "$LINK" ]; then
    rm "$LINK" && echo "Symlink removed"
elif [ -e "$LINK" ]; then
    echo "WARNING: ${LINK} is not a symlink, left untouched" >&2
fi

if [ -d "$ROOT_DIR" ]; then
    rm -rf "$ROOT_DIR" && echo "Directory removed"
fi

if [ -n "$DB_NAME" ]; then
    mysql_cmd -e "DROP DATABASE \`${DB_NAME}\`" && echo "Database removed"
fi

if [ -n "$INDEX_PREFIX" ]; then
    # Magento index names look like <prefix>_<entity>_<store_id>_v<N>
    for index in $(curl -s "${SEARCH_HOST}/_cat/indices?h=index" | grep -E "^${INDEX_PREFIX}_[a-z]+_[0-9]+_v[0-9]+$"); do
        curl -s -X DELETE "${SEARCH_HOST}/${index}" > /dev/null && echo "Search index ${index} removed"
    done
fi

echo "Done" >&2
