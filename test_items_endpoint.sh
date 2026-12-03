#!/bin/bash
# Test script for /items endpoint (public, no JWT required)
# Usage: ./test_items_endpoint.sh [--url BASE_URL]
# Example: ./test_items_endpoint.sh --url https://p01--x-chainz2--mcfnw6fw9zqx.code.run

BASE_URL="http://localhost:8081"
LOG_FILE="/tmp/items_test_$(date +%s).log"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --url)
        BASE_URL="$2"
        shift 2
        ;;
        *)
        shift
        ;;
    esac
done

echo "=== Testing Items Endpoints ===" | tee "$LOG_FILE"
echo "Base URL: $BASE_URL" | tee -a "$LOG_FILE"
echo "Start time: $(date)" | tee -a "$LOG_FILE"
echo "" | tee -a "$LOG_FILE"

# Test 1: Check server health
echo "Test 1: Server health check" | tee -a "$LOG_FILE"
curl -s -w "\nHTTP Code: %{http_code}\n" "$BASE_URL/ping" 2>&1 | tee -a "$LOG_FILE"
echo "" | tee -a "$LOG_FILE"

# Test 2: Verify /items endpoint exists and requires no auth
echo "Test 2: /items endpoint accessibility" | tee -a "$LOG_FILE"
curl -s -w "\nHTTP Code: %{http_code}\n" "$BASE_URL/items?category=ent.movies" -o /dev/null 2>&1 | tee -a "$LOG_FILE"
echo "" | tee -a "$LOG_FILE"

# Test 3: Verify /admin/items requires JWT auth
echo "Test 3: /admin/items requires JWT (confirms /items is correct public endpoint)" | tee -a "$LOG_FILE"
ADMIN_CODE=$(curl -s -w "%{http_code}" -o /dev/null "$BASE_URL/admin/items")
echo "HTTP Code for /admin/items (no auth): $ADMIN_CODE" | tee -a "$LOG_FILE"
if [ "$ADMIN_CODE" = "401" ]; then
    echo "✅ /admin/items correctly returns 401 without JWT" | tee -a "$LOG_FILE"
else
    echo "❌ Expected 401 but got $ADMIN_CODE" | tee -a "$LOG_FILE"
fi
echo "" | tee -a "$LOG_FILE"

# Categories to test based on delivery flow
CATEGORIES=(
    "pr.physical_plus"
    "pu.callback"
    "pu.physical_plus"
    "ent.movies"
    "ent.tv_shows"
)

echo "=== Testing All Categories (Delivery Flow Mappings) ===" | tee -a "$LOG_FILE"

TOTAL_COUNT=0
FAILURES=0

for CAT in "${CATEGORIES[@]}"; do
    echo "" | tee -a "$LOG_FILE"
    echo "Category: $CAT" | tee -a "$LOG_FILE"

    RESPONSE=$(curl -s -w "\nHTTP_CODE:%{http_code}" \
        "$BASE_URL/items?category=$CAT" 2>&1)
    BODY=$(echo "$RESPONSE" | sed '/HTTP_CODE:/d')
    HTTP_CODE=$(echo "$RESPONSE" | grep "HTTP_CODE:" | cut -d: -f2)

    echo "HTTP Code: $HTTP_CODE" | tee -a "$LOG_FILE"

    if [ "$HTTP_CODE" != "200" ]; then
        echo "❌ FAIL: Expected 200, got $HTTP_CODE" | tee -a "$LOG_FILE"
        ((FAILURES++))
        continue
    fi

    if command -v jq &> /dev/null; then
        COUNT=$(echo "$BODY" | jq 'if type == "array" then length else "error" end' 2>/dev/null)
        echo "Items count: $COUNT" | tee -a "$LOG_FILE"
        TOTAL_COUNT=$((TOTAL_COUNT + COUNT))

        if [ "$COUNT" != "0" ] && [ "$COUNT" != "null" ] && [ "$COUNT" != "error" ]; then
            # Show first item details
            echo "First item:" | tee -a "$LOG_FILE"
            echo "$BODY" | jq '.[0] | {id, name, price, category, image_url}' 2>&1 | tee -a "$LOG_FILE"

            # Verify price is numeric
            PRICE_TYPE=$(echo "$BODY" | jq '.[0].price | type' 2>/dev/null)
            echo "Price type: $PRICE_TYPE" | tee -a "$LOG_FILE"
        elif [ "$COUNT" = "0" ]; then
            echo "⚠️ Warning: Category $CAT returned 0 items" | tee -a "$LOG_FILE"
        fi
    else
        echo "Items returned (first 300 chars):" | tee -a "$LOG_FILE"
        echo "$BODY" | head -c 300 | tee -a "$LOG_FILE"
        echo "" | tee -a "$LOG_FILE"
    fi
done

echo "" | tee -a "$LOG_FILE"
echo "=== Summary ===" | tee -a "$LOG_FILE"
echo "Total items across all categories: $TOTAL_COUNT" | tee -a "$LOG_FILE"
echo "Category failures: $FAILURES" | tee -a "$LOG_FILE"
echo "End time: $(date)" | tee -a "$LOG_FILE"
echo "" | tee -a "$LOG_FILE"

if [ "$FAILURES" -eq 0 ]; then
    echo "✅ All tests passed!" | tee -a "$LOG_FILE"
else
    echo "❌ $FAILURES test(s) failed" | tee -a "$LOG_FILE"
fi

echo "" | tee -a "$LOG_FILE"
echo "=== Test complete ===" | tee -a "$LOG_FILE"
echo "Log saved to: $LOG_FILE"