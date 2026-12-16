# The Rotated Secret Payload should look something like this:
# {
#   "access_id": "p-oki4w02qfz9c",
#   "k8s_auth_config_name": "cg-lab-aks",
#   "gateway_url": "https://gw-config.cg2.cs.akeyless.fans",
#   "rotated_secret_1_path": "/Azure KV Cg Rotated Secret 1",
#   "rotated_secret_2_path": "/Azure KV Cg Rotated Secret 2",
#   "azure_key_vault_secret_id": "https://cg-akl.vault.azure.net/secrets/azure-sp-ready",
#   "usc_path": "/AKV - USC - cg-akl"
# }
# For more information, visit https://docs.akeyless.io/docs/create-a-custom-rotated-secret

akeyless update > /dev/null 2>&1

function run_rotate() {
    PAYLOAD=$(echo "$*" | base64 -d)
    PAYLOAD_VALUE=$(echo "$PAYLOAD" | jq -r .payload)
    
    # Extracting required fields from PAYLOAD_VALUE
    ACCESS_ID=$(printf '%s' "$PAYLOAD_VALUE" | jq -r .access_id)
    K8S_AUTH_CONFIG_NAME=$(printf '%s' "$PAYLOAD_VALUE" | jq -r .k8s_auth_config_name)
    # Prefer trusted AKEYLESS_GATEWAY_URL from the pod environment over payload input
    GATEWAY_URL="${AKEYLESS_GATEWAY_URL:-$(printf '%s' "$PAYLOAD_VALUE" | jq -r '.gateway_url // empty')}"
    if [[ ! "$GATEWAY_URL" =~ ^https://[A-Za-z0-9._-]+(:[0-9]+)?(/.*)?$ ]]; then
        echo "ERROR: gateway_url must be a valid https:// URL" >&2
        return 1
    fi
    if [[ -n "${ALLOWED_GATEWAY_HOSTS:-}" ]]; then
        GW_HOST=$(printf '%s' "$GATEWAY_URL" | sed -E 's|^https://([^/:]+).*|\1|')
        if [[ ",${ALLOWED_GATEWAY_HOSTS}," != *",${GW_HOST},"* ]]; then
            echo "ERROR: gateway host is not in ALLOWED_GATEWAY_HOSTS" >&2
            return 1
        fi
    fi
    ROTATED_SECRET_1_PATH=$(printf '%s' "$PAYLOAD_VALUE" | jq -r .rotated_secret_1_path)
    ROTATED_SECRET_2_PATH=$(printf '%s' "$PAYLOAD_VALUE" | jq -r .rotated_secret_2_path)
    AZURE_KEY_VAULT_SECRET_ID=$(printf '%s' "$PAYLOAD_VALUE" | jq -r .azure_key_vault_secret_id)
    USC_PATH=$(printf '%s' "$PAYLOAD_VALUE" | jq -r .usc_path)
    
    # Authenticate with Akeyless CLI
    AUTH_RESPONSE=$(akeyless auth --access-id "$ACCESS_ID" --access-type k8s --k8s-auth-config-name "$K8S_AUTH_CONFIG_NAME" --gateway-url "$GATEWAY_URL" --json 2>/dev/null)
    TOKEN=$(printf '%s' "$AUTH_RESPONSE" | jq -r '.token')
    
    # Describe rotated secrets
    ROTATED_SECRET_1=$(akeyless describe-item -n "$ROTATED_SECRET_1_PATH" --token "$TOKEN" --json 2>/dev/null)
    ROTATED_SECRET_2=$(akeyless describe-item -n "$ROTATED_SECRET_2_PATH" --token "$TOKEN" --json 2>/dev/null)
    
    LAST_ROTATION_1=$(printf '%s' "$ROTATED_SECRET_1" | jq -r '.last_rotation_date')
    LAST_ROTATION_2=$(printf '%s' "$ROTATED_SECRET_2" | jq -r '.last_rotation_date')
    
    # Convert dates to epoch for comparison
    EPOCH_ROTATION_1=$(date -d "$LAST_ROTATION_1" +"%s")
    EPOCH_ROTATION_2=$(date -d "$LAST_ROTATION_2" +"%s")
    CURRENT_TIME=$(date -u +"%s")
    
    # Determine the oldest secret
    if [ "$EPOCH_ROTATION_1" -lt "$EPOCH_ROTATION_2" ]; then
        OLDEST_SECRET_PATH="$ROTATED_SECRET_1_PATH"
        ACTIVE_SECRET_PATH="$ROTATED_SECRET_2_PATH"
        OLDEST_ROTATION=$EPOCH_ROTATION_1
    else
        OLDEST_SECRET_PATH="$ROTATED_SECRET_2_PATH"
        ACTIVE_SECRET_PATH="$ROTATED_SECRET_1_PATH"
        OLDEST_ROTATION=$EPOCH_ROTATION_2
    fi
    
    ACTION_TAKEN=false
    
    # Check if the oldest secret is older than 30 minutes
    if [ $((CURRENT_TIME - OLDEST_ROTATION)) -gt 1800 ]; then
        # Get value of the oldest secret
        SECRET_VALUE=$(akeyless rotated-secret get-value -n "$OLDEST_SECRET_PATH" --token "$TOKEN" --json 2>/dev/null)
        
        # Update Azure Key Vault Secret using USC
        USC_UPDATE_RESPONSE=$(akeyless usc update -n "$USC_PATH" --gateway-url "$GATEWAY_URL" -s "$AZURE_KEY_VAULT_SECRET_ID" -v "$SECRET_VALUE" --token "$TOKEN" --json 2>/dev/null)
        ACTION_TAKEN=true
    fi
    
    # Prepare the payload to return with additional information
    PAYLOAD_JSON=$(echo "$PAYLOAD_VALUE" | jq -c --arg active_secret_path "$ACTIVE_SECRET_PATH" --argjson action_taken "$ACTION_TAKEN" \
    '. + {active_secret_path: $active_secret_path, action_taken: $action_taken}')
    PAYLOAD_JSON=$(echo -n "$PAYLOAD_JSON" | jq -Rsa . | sed -e 's/\\n//g' -e 's/\\t//g')
    PAYLOAD_JSON=$(echo -n "{ \"payload\": $PAYLOAD_JSON }")
    echo -n "$PAYLOAD_JSON"
}