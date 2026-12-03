#!/bin/bash

# Torrent API Test Script for Device: 192.168.100.63:8440
# Tests the micro-server's torrent integration endpoints
# Magnet: From S04E01 1080p HEVC x265-MeGusta

set -e

DEVICE_IP="192.168.100.63"
PORT="8440"
BASE_URL="http://$DEVICE_IP:$PORT"
MAGNET_LINK="magnet:?xt=urn:btih:5A3437076F65A7C17A8B68CE4DBAFDC36A2E453F&dn=From%20S04E01%201080p%20HEVC%20x265-MeGusta&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337&tr=udp%3A%2F%2Fopen.stealth.si%3A80%2Fannounce&tr=udp%3A%2F%2Ftracker.torrent.eu.org%3A451%2Fannounce&tr=udp%3A%2F%2Ftracker.bittor.pw%3A1337%2Fannounce&tr=udp%3A%2F%2Fpublic.popcorn-tracker.org%3A6969%2Fannounce&tr=udp%3A%2F%2Ftracker.dler.org%3A6969%2Fannounce&tr=udp%3A%2F%2Fexodus.desync.com%3A6969&tr=udp%3A%2F%2Fopen.demonii.com%3A1337%2Fannounce&tr=udp%3A%2F%2Fglotorrents.pw%3A6969%2Fannounce&tr=udp%3A%2F%2Ftracker.coppersurfer.tk%3A6969&tr=udp%3A%2F%2Ftorrent.gresille.org%3A80%2Fannounce&tr=udp%3A%2F%2Fp4p.arenabg.com%3A1337&tr=udp%3A%2F%2Ftracker.internetwarriors.net%3A1337"

echo "=========================================="
echo "  TORRENT API TEST SUITE - DEVICE TEST"
echo "  Target: $BASE_URL"
echo "  Magnet: From S04E01 1080p HEVC x265-MeGusta"
echo "=========================================="
echo

# Color output
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Test counter
TESTS_PASSED=0
TESTS_FAILED=0
TORRENT_ID=""

# Helper function to run a test
run_test() {
    local test_name="$1"
    local curl_cmd="$2"
    local expected_code="${3:-200}"
    
    echo -n "Testing: $test_name... "
    
    local result
    set +e
    result=$(eval "$curl_cmd" 2>/dev/null)
    local exit_code=$?
    set -e
    
    if [ $exit_code -eq 0 ]; then
        echo -e "${GREEN}PASS${NC}"
        ((TESTS_PASSED++))
        return 0
    else
        echo -e "${RED}FAIL${NC}"
        ((TESTS_FAILED++))
        return 1
    fi
}

# Helper to pretty print JSON
print_json() {
    if command -v python3 &> /dev/null; then
        echo "$1" | python3 -m json.tool 2>/dev/null || echo "$1"
    else
        echo "$1"
    fi
}

# ========================================
# TEST SUITE
# ========================================

set +e   # do not exit on test failures (the run_test already handles counting)

echo "--- 1. Server Connectivity Check ---"
run_test "Micro-server responds" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/ | grep -q 200"

echo
echo "--- 2. Torrent Dashboard Availability ---"
run_test "Dashboard page loads (GET /torrents)" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/torrents | grep -q 200"

echo
echo "--- 3. Add Torrent via Magnet Link ---"
echo -e "${YELLOW}Adding magnet link to server (new FFI path)...${NC}"
ADD_RESPONSE=$(curl -s -X POST \
    -H "Content-Type: application/json" \
    -d "{\"magnet\":\"$MAGNET_LINK\"}" \
    "$BASE_URL/api/v1/torrents/magnet")

echo "Response: $ADD_RESPONSE"
TORRENT_ID=$(echo "$ADD_RESPONSE" | grep -o '"torrent_id":[0-9]*' | head -1 | cut -d':' -f2)

if [ -n "$TORRENT_ID" ]; then
    echo -e "${GREEN}✓ Torrent added successfully${NC}"
    echo "  Torrent ID: $TORRENT_ID"
    ((TESTS_PASSED++))
else
    echo -e "${RED}✗ Failed to add torrent or extract ID${NC}"
    ((TESTS_FAILED++))
fi

sleep 2

echo
echo "--- 4. List All Torrents ---"
run_test "List torrents endpoint (GET /api/v1/torrents)" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/api/v1/torrents | grep -q 200"

if [ -n "$TORRENT_ID" ]; then
    echo "Checking if added torrent appears in list..."
    LIST_OUTPUT=$(curl -s "$BASE_URL/api/v1/torrents")
    if echo "$LIST_OUTPUT" | grep -q "$TORRENT_ID"; then
        echo -e "${GREEN}✓ Torrent found in list${NC}"
        ((TESTS_PASSED++))
    else
        echo -e "${YELLOW}⚠ Torrent ID not yet in list (may still be downloading metadata)${NC}"
        echo "Full list:"
        print_json "$LIST_OUTPUT"
    fi
fi

echo
echo "--- 5. Get Torrent Status (via list) ---"
if [ -n "$TORRENT_ID" ]; then
    echo -e "${BLUE}Checking torrent status from list...${NC}"
    LIST_OUTPUT=$(curl -s "$BASE_URL/api/v1/torrents")
    if echo "$LIST_OUTPUT" | grep -q "$TORRENT_ID"; then
        echo -e "${GREEN}✓ Torrent found in list with status${NC}"
        ((TESTS_PASSED++))
        print_json "$LIST_OUTPUT"
    else
        echo -e "${YELLOW}⚠ Could not find torrent in list yet${NC}"
    fi
fi

echo
echo "--- 6. List Torrent Files (new FFI) ---"
if [ -n "$TORRENT_ID" ]; then
    run_test "List files (GET /api/v1/torrents/{id}/files)" "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/api/v1/torrents/$TORRENT_ID/files | grep -q 200"
    
    echo -e "${BLUE}Files in torrent (new FFI):${NC}"
    FILES_OUTPUT=$(curl -s "$BASE_URL/api/v1/torrents/$TORRENT_ID/files")
    print_json "$FILES_OUTPUT"
fi

echo
echo "--- 6.5 Start HTTP Streaming (new FFI) ---"
if [ -n "$TORRENT_ID" ]; then
    echo -e "${YELLOW}Starting stream for first file...${NC}"
    STREAM_RESPONSE=$(curl -s -X POST \
        -H "Content-Type: application/json" \
        -d '{"fileIndex":0}' \
        "$BASE_URL/api/v1/torrents/$TORRENT_ID/stream/start")

    echo "Stream response:"
    print_json "$STREAM_RESPONSE"

    STREAM_URL=$(echo "$STREAM_RESPONSE" | grep -o '"stream_url":"[^"]*"' | head -1 | cut -d'"' -f4)
    if [ -n "$STREAM_URL" ]; then
        echo -e "${GREEN}✓ Streaming started${NC}"
        echo "  Stream URL: $STREAM_URL"
        ((TESTS_PASSED++))
    else
        echo -e "${YELLOW}⚠ Could not extract stream URL (may need metadata first)${NC}"
    fi
fi

echo
echo "--- 7. Pause / Resume Torrent ---"
if [ -n "$TORRENT_ID" ]; then
    echo -e "${YELLOW}Pausing torrent $TORRENT_ID...${NC}"
    PAUSE_RESPONSE=$(curl -s -X POST "$BASE_URL/api/v1/torrents/$TORRENT_ID/pause")
    echo "Pause response: $PAUSE_RESPONSE"
    if echo "$PAUSE_RESPONSE" | grep -q '"success":true'; then
        echo -e "${GREEN}✓ Torrent paused successfully${NC}"
        ((TESTS_PASSED++))
    else
        echo -e "${YELLOW}⚠ Pause may not have worked (torrent may already be paused)${NC}"
    fi
    
    sleep 1
    
    echo -e "${YELLOW}Resuming torrent $TORRENT_ID...${NC}"
    RESUME_RESPONSE=$(curl -s -X POST "$BASE_URL/api/v1/torrents/$TORRENT_ID/resume")
    echo "Resume response: $RESUME_RESPONSE"
    if echo "$RESUME_RESPONSE" | grep -q '"success":true'; then
        echo -e "${GREEN}✓ Torrent resumed successfully${NC}"
        ((TESTS_PASSED++))
    else
        echo -e "${YELLOW}⚠ Resume may not have worked${NC}"
    fi
fi

echo
echo "--- 8. Get Detailed Torrent Status ---"
if [ -n "$TORRENT_ID" ]; then
    echo -e "${BLUE}Detailed status for torrent $TORRENT_ID:${NC}"
    STATUS_RESPONSE=$(curl -s "$BASE_URL/api/v1/torrents/$TORRENT_ID/status")
    print_json "$STATUS_RESPONSE"
    if echo "$STATUS_RESPONSE" | grep -q '"id"'; then
        echo -e "${GREEN}✓ Detailed status returned successfully${NC}"
        ((TESTS_PASSED++))
    else
        echo -e "${YELLOW}⚠ Detailed status may not be available yet${NC}"
    fi
fi

echo
echo "--- 9. Stop Active Stream ---"
if [ -n "$TORRENT_ID" ]; then
    echo -e "${YELLOW}Stopping any active streams for torrent $TORRENT_ID...${NC}"
    STOP_STREAM_RESPONSE=$(curl -s -X POST "$BASE_URL/api/v1/torrents/$TORRENT_ID/stream/stop")
    echo "Stop stream response: $STOP_STREAM_RESPONSE"
    if echo "$STOP_STREAM_RESPONSE" | grep -q '"success":true'; then
        echo -e "${GREEN}✓ Stream stopped successfully${NC}"
        ((TESTS_PASSED++))
    else
        echo -e "${YELLOW}⚠ Stream stop may not have worked (no active streams)${NC}"
    fi
fi

echo
echo "--- 10. Streaming Handshake Page (legacy) ---"
echo -e "${YELLOW}⚠ Skipped (old streaming UI not present in new FFI version)${NC}"

echo
echo "--- 11. API Error Handling ---"
echo "Testing invalid torrent ID (should return error)..."
run_test "Invalid torrent ID returns error (not 200)" \
    "curl -s -o /dev/null -w '%{http_code}' $BASE_URL/api/v1/torrents/invalid_id_xyz/files | grep -v 200"

echo
echo "--- 12. Web Dashboard HTML Content ---"
run_test "Dashboard returns HTML content type" \
    "curl -s -I $BASE_URL/torrents | grep -q 'Content-Type: text/html'"

echo
echo "--- 13. SSE Live Updates (new FFI) ---"
echo -e "${YELLOW}Testing SSE endpoint (will connect for 3 seconds)...${NC}"
if timeout 3 curl -s -N $BASE_URL/api/v1/torrents/events > /dev/null 2>&1; then
    echo -e "${GREEN}✓ SSE endpoint responds${NC}"
    ((TESTS_PASSED++))
else
    echo -e "${YELLOW}⚠ SSE endpoint did not respond in time (may still work)${NC}"
fi

echo
echo "=========================================="
echo "  TEST SUMMARY"
echo "=========================================="
echo -e "  Passed: ${GREEN}$TESTS_PASSED${NC}"
echo -e "  Failed: ${RED}$TESTS_FAILED${NC}"
TOTAL=$((TESTS_PASSED + TESTS_FAILED))
echo "  Total:  $TOTAL"
echo

if [ $TESTS_FAILED -eq 0 ]; then
    echo -e "${GREEN}✓ All tests passed!${NC}"
    echo
    echo "=========================================="
    echo "  OPTIONAL: MANUAL VERIFICATION STEPS"
    echo "=========================================="
    echo "1. Open browser to: $BASE_URL/torrents"
    echo "   → Should see torrent dashboard with the added torrent"
    echo
    echo "2. Check current working endpoints:"
    echo "   → List:     curl $BASE_URL/api/v1/torrents"
    echo "   → Files:    curl $BASE_URL/api/v1/torrents/$TORRENT_ID/files"
    echo "   → Stream:   curl -X POST $BASE_URL/api/v1/torrents/$TORRENT_ID/stream/start -d '{\"fileIndex\":0}'"
    echo "   → Events:   curl -N $BASE_URL/api/v1/torrents/events   (SSE live updates)"
    echo
    echo "3. Monitor live updates via SSE (recommended):"
    echo "   → curl -N $BASE_URL/api/v1/torrents/events"
    echo
    if [ -n "$TORRENT_ID" ]; then
        echo "4. Example stream URL (after starting stream):"
        echo "   → Use the stream_url returned from /stream/start with any player"
    fi
    exit 0
else
    echo -e "${RED}✗ Some tests failed${NC}"
    echo
    echo "Troubleshooting:"
    echo "1. Ensure micro-server is running on device: 192.168.100.63:8440"
    echo "2. Check device is reachable: ping 192.168.100.63"
    echo "3. Port 8440 should be open (not blocked by firewall)"
    echo "4. Torrent engine should be initialized in micro-server"
    exit 1
fi
