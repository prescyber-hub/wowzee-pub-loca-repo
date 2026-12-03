#!/bin/bash

# Torrent API Test Script
# Tests the micro-server's torrent integration endpoints
# Target: http://localhost:8440
# Magnet URL: magnet:?xt=urn:btih:5A3437076F65A7C17A8B68CE4DBAFDC36A2E453F

set -e

BASE_URL="http://localhost:8440"
MAGNET_LINK="magnet:?xt=urn:btih:5A3437076F65A7C17A8B68CE4DBAFDC36A2E453F&dn=From%20S04E01%201080p%20HEVC%20x265-MeGusta&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337&tr=udp%3A%2F%2Fopen.stealth.si%3A80%2Fannounce&tr=udp%3A%2F%2Ftracker.torrent.eu.org%3A451%2Fannounce&tr=udp%3A%2F%2Ftracker.bittor.pw%3A1337%2Fannounce&tr=udp%3A%2F%2Fpublic.popcorn-tracker.org%3A6969%2Fannounce&tr=udp%3A%2F%2Ftracker.dler.org%3A6969%2Fannounce&tr=udp%3A%2F%2Fexodus.desync.com%3A6969&tr=udp%3A%2F%2Fopen.demonii.com%3A1337%2Fannounce&tr=udp%3A%2F%2Fglotorrents.pw%3A6969%2Fannounce&tr=udp%3A%2F%2Ftracker.coppersurfer.tk%3A6969&tr=udp%3A%2F%2Ftorrent.gresille.org%3A80%2Fannounce&tr=udp%3A%2F%2Fp4p.arenabg.com%3A1337&tr=udp%3A%2F%2Ftracker.internetwarriors.net%3A1337"

echo "=========================================="
echo "  TORRENT API TEST SUITE"
echo "  Target: $BASE_URL"
echo "  Magnet: From S04E01 1080p HEVC x265-MeGusta"
echo "=========================================="
echo

# Color output
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Test counter
TESTS_PASSED=0
TESTS_FAILED=0

# Helper function to run a test
run_test() {
    local test_name="$1"
    local curl_cmd="$2"
    local expected_code="${3:-200}"
    
    echo -n "Testing: $test_name... "
    
    if eval "$curl_cmd" > /dev/null 2>&1; then
        echo -e "${GREEN}PASS${NC}"
        ((TESTS_PASSED++))
        return 0
    else
        echo -e "${RED}FAIL${NC}"
        ((TESTS_FAILED++))
        return 1
    fi
}

# Helper to extract torrent ID from response
get_torrent_id() {
    curl -s -X POST \
        -H "Content-Type: application/json" \
        -d "{\"uri\":\"$MAGNET_LINK\"}" \
        "$BASE_URL/torrents/api/add" | grep -o '"id":"[^"]*"' | cut -d'"' -f4
}

# ========================================
# TEST SUITE
# ========================================

echo "--- 1. Server Health Check ---"
run_test "Micro-server is running" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/ | grep -q 200"

echo
echo "--- 2. Torrent DashboardAvailability ---"
run_test "Dashboard page loads" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/torrents | grep -q 200"

echo
echo "--- 3. Add Torrent (Magnet Link) ---"
echo "Adding magnet link to server..."
TORRENT_ID=$(get_torrent_id)

if [ -n "$TORRENT_ID" ]; then
    echo -e "${GREEN}✓ Torrent added successfully${NC}"
    echo "  Torrent ID: $TORRENT_ID"
else
    echo -e "${RED}✗ Failed to add torrent${NC}"
    ((TESTS_FAILED++))
fi

echo
echo "--- 4. List Torrents ---"
run_test "List torrents endpoint" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/torrents/api/list | grep -q 200"

if [ -n "$TORRENT_ID" ]; then
    echo "Checking if added torrent appears in list..."
    LIST_OUTPUT=$(curl -s "$BASE_URL/torrents/api/list")
    if echo "$LIST_OUTPUT" | grep -q "$TORRENT_ID"; then
        echo -e "${GREEN}✓ Torrent found in list${NC}"
        ((TESTS_PASSED++))
    else
        echo -e "${RED}✗ Torrent not in list${NC}"
        ((TESTS_FAILED++))
    fi
fi

echo
echo "--- 5. Get Torrent Status ---"
if [ -n "$TORRENT_ID" ]; then
    run_test "Get torrent status" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/torrents/api/$TORRENT_ID/status | grep -q 200"
    
    echo "Torrent status details:"
    curl -s "$BASE_URL/torrents/api/$TORRENT_ID/status" | python3 -m json.tool 2>/dev/null || curl -s "$BASE_URL/torrents/api/$TORRENT_ID/status"
fi

echo
echo "--- 6. List Torrent Files ---"
if [ -n "$TORRENT_ID" ]; then
    run_test "List files in torrent" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/torrents/$TORRENT_ID/files | grep -q 200"
    
    echo "Files in torrent:"
    curl -s "$BASE_URL/torrents/$TORRENT_ID/files" | python3 -m json.tool 2>/dev/null || curl -s "$BASE_URL/torrents/$TORRENT_ID/files"
fi

echo
echo "--- 7. List Torrent Peers ---"
if [ -n "$TORRENT_ID" ]; then
    run_test "Get peer list" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/torrents/$TORRENT_ID/peers | grep -q 200"
fi

echo
echo "--- 8. Toggle Sequential Mode ---"
if [ -n "$TORRENT_ID" ]; then
    run_test "Enable sequential mode" "curl -s -X POST -H 'Content-Type: application/json' -d '{\"enabled\":true}' $BASE_URL/torrents/api/$TORRENT_ID/sequential -o /dev/null"
fi

echo
echo "--- 9. Pause/Resume Torrent ---"
if [ -n "$TORRENT_ID" ]; then
    run_test "Pause torrent" "curl -s -X POST $BASE_URL/torrents/api/$TORRENT_ID/pause -o /dev/null"
    sleep 1
    run_test "Resume torrent" "curl -s -X POST $BASE_URL/torrents/api/$TORRENT_ID/resume -o /dev/null"
fi

echo
echo "--- 10. Streaming Handshake Page ---"
if [ -n "$TORRENT_ID" ]; then
    run_test "Streaming handshake page loads" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/stream-content/$TORRENT_ID | grep -q 200"
    
    echo "Checking streaming session endpoint..."
    curl -s "$BASE_URL/stream-content/$TORRENT_ID/session" | python3 -m json.tool 2>/dev/null || echo "Stream session response received"
fi

echo
echo "=========================================="
echo "  TEST SUMMARY"
echo "=========================================="
echo -e "  Passed: ${GREEN}$TESTS_PASSED${NC}"
echo -e "  Failed: ${RED}$TESTS_FAILED${NC}"
echo "  Total:  $((TESTS_PASSED + TESTS_FAILED))"
echo

if [ $TESTS_FAILED -eq 0 ]; then
    echo -e "${GREEN}✓ All tests passed!${NC}"
    exit 0
else
    echo -e "${RED}✗ Some tests failed${NC}"
    exit 1
fi
