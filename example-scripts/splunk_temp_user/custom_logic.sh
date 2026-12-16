# Required environment variables to the custom-server (recommended to pass as secrets):
# SPLUNK_AUSR - Splunk administrative username (with permissions to create/delete a new user)
# SPLUNK_APWD - Splunk password matching the user above
# SPLUNK_URL - Splunk base URL e.g. https://splunk.mydomain.com:8089
# USER_ROLE - The Splunk role to add the user to, e.g. user
# Optional:
# SPLUNK_CA_CERT - Path to custom CA certificate bundle for verifying Splunk TLS
# For more information, visit https://docs.akeyless.io/docs/custom-producer

function _splunk_curl() {
    if [[ ! "${SPLUNK_URL:-}" =~ ^https:// ]]; then
        echo "ERROR: SPLUNK_URL must use https://" >&2
        return 1
    fi
    local ca_args=()
    if [[ -n "${SPLUNK_CA_CERT:-}" ]]; then
        ca_args=(--cacert "$SPLUNK_CA_CERT")
    fi
    # Pass Basic Auth via curl config on stdin so credentials are not exposed in process arguments
    printf 'user = "%s:%s"\n' "$SPLUNK_AUSR" "$SPLUNK_APWD" | curl -f -s -K - "${ca_args[@]}" "$@"
}

function run_create() {
    PAYLOAD=$(echo "$*" | base64 -d)
    PAYLOAD_VALUE=$(printf '%s' "$PAYLOAD" | jq -r .)

    NEW_USER="tmp.$(dd bs=1000 count=1 if=/dev/urandom status=none | tr -dc '[:alnum:]' | head -c 10)"
    NEW_PASS="$(dd bs=1000 count=1 if=/dev/urandom status=none | tr -dc '[:alnum:]' | head -c 10)1xV"
    _splunk_curl "${SPLUNK_URL}/services/authentication/users" \
        --data-urlencode "output_mode=json" \
        --data-urlencode "name=${NEW_USER}" \
        --data-urlencode "password=${NEW_PASS}" \
        --data-urlencode "roles=${USER_ROLE}" | jq . >/dev/null
    jq -n --arg user "$NEW_USER" --arg pass "$NEW_PASS" \
        '{id: $user, response: {username: $user, password: $pass}}'
}

function run_revoke() {
    PAYLOAD=$(echo "$*" | base64 -d)
    PAYLOAD_VALUE=$(printf '%s' "$PAYLOAD" | jq -r .)

    USER1=$(printf '%s' "$PAYLOAD_VALUE" | jq -r '.ids[0]')
    USER1=$(printf '%s' "$USER1" | sed -E 's/^tmp\.[0-9a-zA-Z]+_//')
    if [[ ! "$USER1" =~ ^[A-Za-z0-9._-]+$ ]]; then
        echo "ERROR: invalid Splunk username" >&2
        return 1
    fi
    _splunk_curl -X DELETE "${SPLUNK_URL}/services/authentication/users/${USER1}?output_mode=json" | jq . >/dev/null
    jq -n --arg user "$USER1" '{revoked: [$user], message: ("User [" + $user + "] was successfully deleted")}'
}
