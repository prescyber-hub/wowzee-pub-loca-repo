# Frontend-Backend Integration Guide
## Token Management & Environment Switching

### Overview

This guide documents the authentication system and environment switching mechanism for the Loca V6 dashboard, addressing the token management issues and frontend/backend interface switching problems.

## 🔐 Token Management System

### Authentication Flow

#### 1. Initial Authentication
```javascript
// Frontend authentication process
async function checkAndLoadToken() {
  if (token) {
    // Verify existing token
    const response = await fetch(`${BASE_URL}/verify-token`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}` }
    });
    
    if (response.ok) {
      // Token valid - load dashboard
      loadDashboard();
    } else {
      // Token invalid - attempt auto-login
      await autoLogin();
    }
  } else {
    // No token - attempt auto-login
    await autoLogin();
  }
}
```

#### 2. Auto-Login Process
```javascript
async function autoLogin() {
  const response = await fetch(`${BASE_URL}/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      username: DEFAULT_USERNAME,  // "admin_p2p"
      password: DEFAULT_PASSWORD   // "P2P@Admin2025!"
    })
  });
  
  if (response.ok) {
    const data = await response.json();
    token = data.token;
    localStorage.setItem("adminToken", token);
    return true;
  }
  return false;
}
```

### Token Storage & Management

#### Storage Locations
1. **localStorage**: `adminToken` - Primary storage for dashboard persistence
2. **Cookie**: `adminToken` - Used for server-side authentication
3. **Memory**: `token` variable - Runtime token for API calls

#### Token Validation
```javascript
function apiCall(endpoint, options = {}) {
  if (!token) {
    console.error("No token available for API call");
    return Promise.reject(new Error("No token"));
  }
  
  const headers = {
    "Content-Type": "application/json",
    Authorization: `Bearer ${token}`,
    ...options.headers,
  };
  
  return fetch(`${BASE_URL}${endpoint}`, { ...options, headers });
}
```

### Token Issues & Solutions

#### Issue 1: Token Not Persisting
**Problem**: Token gets lost when switching between environments
**Solution**: Ensure both localStorage and cookie are set during login

```javascript
// Enhanced login function
function handleLoginSuccess(token) {
  // Set in localStorage for JavaScript access
  localStorage.setItem("adminToken", token);
  
  // Set cookie for server-side access
  document.cookie = `adminToken=${token}; path=/; max-age=86400`;
  
  // Update runtime variable
  window.token = token;
}
```

#### Issue 2: Token Conflicts Between Environments
**Problem**: Production token conflicts with local development
**Solution**: Environment-specific token storage

```javascript
// Environment-aware token storage
function getStorageKey() {
  const env = localStorage.getItem("platform") || "local";
  return `adminToken_${env}`;
}

function saveToken(token) {
  const key = getStorageKey();
  localStorage.setItem(key, token);
  
  // Also set generic key for backward compatibility
  localStorage.setItem("adminToken", token);
}

function getToken() {
  const key = getStorageKey();
  return localStorage.getItem(key) || localStorage.getItem("adminToken");
}
```

#### Issue 3: Chunk Upload Authentication Failures
**Problem**: 500 errors on chunk upload due to missing/invalid tokens
**Solution**: Enhanced token validation for upload operations

```javascript
async function performUploadAPK() {
  // Validate token before upload
  if (!token) {
    showMessage("Authentication required. Please login.", "error");
    return;
  }
  
  // Verify token is still valid
  const verifyResponse = await fetch(`${BASE_URL}/verify-token`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}` }
  });
  
  if (!verifyResponse.ok) {
    showMessage("Session expired. Please login again.", "error");
    await autoLogin();
    return;
  }
  
  // Proceed with upload...
}
```

## 🌐 Environment Switching System

### Current Implementation

#### Platform Detection
```javascript
// Auto-detect production environment
const isProductionDomain = window.location.origin === PRODUCTION_URL;
const isLocalhost = window.location.hostname === "localhost" || window.location.hostname === "127.0.0.1";

if (isProductionDomain) {
  // Production domain detected - use relative URLs
  BASE_URL = "";
  currentPlatform = "production";
} else if (isLocalhost) {
  // Local development - use platform setting
  if (currentPlatform === "production") {
    BASE_URL = PRODUCTION_URL; // Connect to production backend
  } else {
    BASE_URL = LOCAL_URL; // Connect to local backend
  }
} else {
  // Other domains - use relative URLs
  BASE_URL = "/";
  currentPlatform = "production";
}
```

#### Platform Switching
```javascript
function updatePlatform(platform) {
  currentPlatform = platform;
  localStorage.setItem("platform", platform);

  // Update BASE_URL based on current domain and platform setting
  if (isProductionDomain) {
    BASE_URL = "";
    currentPlatform = "production";
  } else if (isLocalhost) {
    BASE_URL = platform === "local" ? LOCAL_URL : PRODUCTION_URL;
  } else {
    BASE_URL = "/";
    currentPlatform = "production";
  }

  // Update UI
  const label = document.getElementById("platform-label");
  const button = document.getElementById("platform-switch");
  if (label && button) {
    label.textContent = currentPlatform.charAt(0).toUpperCase() + currentPlatform.slice(1);
    button.textContent = `Switch to ${currentPlatform === "local" ? "Production" : "Local"}`;
  }

  // Reload dashboard with new BASE_URL
  if (token) {
    loadDashboard();
  }
}
```

### Environment Switching Issues & Solutions

#### Issue 1: Cannot Switch Back to Local Backend
**Problem**: When hosting dashboard locally, cannot switch to local backend
**Root Cause**: Platform detection logic prevents localhost from using local backend when platform is set to production

**Solution**: Enhanced platform detection with fallback options

```javascript
// Enhanced platform detection
function determineBaseUrl() {
  const storedPlatform = localStorage.getItem("platform");
  const isProductionDomain = window.location.origin === PRODUCTION_URL;
  const isLocalhost = window.location.hostname === "localhost" || window.location.hostname === "127.0.0.1";
  
  // Force local mode if explicitly requested via URL parameter
  const urlParams = new URLSearchParams(window.location.search);
  const forceLocal = urlParams.get('force_local') === 'true';
  
  if (forceLocal && isLocalhost) {
    return LOCAL_URL;
  }
  
  if (isProductionDomain) {
    return ""; // Relative URLs for production domain
  } else if (isLocalhost) {
    // Allow localhost to connect to either local or production backend
    return storedPlatform === "production" ? PRODUCTION_URL : LOCAL_URL;
  } else {
    return "/"; // Relative URLs for other domains
  }
}

// Update BASE_URL determination
let BASE_URL = determineBaseUrl();
```

#### Issue 2: Token Conflicts When Switching
**Problem**: Tokens from one environment don't work in another
**Solution**: Environment-specific token management

```javascript
// Environment-aware authentication
class AuthManager {
  constructor() {
    this.currentEnv = this.detectEnvironment();
    this.tokens = this.loadTokens();
  }
  
  detectEnvironment() {
    if (window.location.origin === PRODUCTION_URL) return "production";
    if (window.location.hostname === "localhost") return "local";
    return "staging";
  }
  
  loadTokens() {
    const tokens = {};
    ["local", "production", "staging"].forEach(env => {
      tokens[env] = localStorage.getItem(`adminToken_${env}`);
    });
    return tokens;
  }
  
  getCurrentToken() {
    return this.tokens[this.currentEnv] || this.tokens.production || null;
  }
  
  saveToken(token) {
    this.tokens[this.currentEnv] = token;
    localStorage.setItem(`adminToken_${this.currentEnv}`, token);
    
    // Also save to generic key for backward compatibility
    localStorage.setItem("adminToken", token);
  }
  
  switchEnvironment(targetEnv) {
    if (this.tokens[targetEnv]) {
      this.currentEnv = targetEnv;
      this.saveToken(this.tokens[targetEnv]);
      return true;
    }
    return false;
  }
}

// Usage
const authManager = new AuthManager();
```

#### Issue 3: Dashboard Reload Issues
**Problem**: Dashboard doesn't properly reload when switching environments
**Solution**: Enhanced reload mechanism

```javascript
function switchEnvironment(newPlatform) {
  // Clear current token to force re-authentication
  localStorage.removeItem("adminToken");
  localStorage.removeItem(`adminToken_${currentPlatform}`);
  
  // Update platform setting
  localStorage.setItem("platform", newPlatform);
  
  // Show loading state
  showLoading("Switching environment...");
  
  // Reload page to pick up new configuration
  setTimeout(() => {
    window.location.reload();
  }, 1000);
}
```

## 🚀 Production Deployment Guide

### 1. Environment Configuration

#### Production Environment
```javascript
const PRODUCTION_URL = "https://p01--x-chainz2--mcfnw6fw9zqx.code.run";
const DEFAULT_USERNAME = "admin_p2p";
const DEFAULT_PASSWORD = "P2P@Admin2025!";
```

#### Local Development
```javascript
const LOCAL_URL = "http://localhost:8081";
const DEFAULT_USERNAME = "admin_p2p";
const DEFAULT_PASSWORD = "P2P@Admin2025!";
```

### 2. Token Management in Production

#### Secure Token Storage
```javascript
// Production token storage with security measures
function secureTokenStorage(token) {
  // Store in localStorage with expiration
  const expiration = Date.now() + (24 * 60 * 60 * 1000); // 24 hours
  localStorage.setItem("adminToken", JSON.stringify({
    token: token,
    expires: expiration
  }));
  
  // Set secure cookie
  const expires = new Date(Date.now() + 24 * 60 * 60 * 1000).toUTCString();
  document.cookie = `adminToken=${token}; path=/; expires=${expires}; Secure; SameSite=Strict`;
}
```

#### Token Refresh Mechanism
```javascript
// Automatic token refresh
async function refreshToken() {
  try {
    const response = await fetch(`${BASE_URL}/refresh-token`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}` }
    });
    
    if (response.ok) {
      const data = await response.json();
      saveToken(data.token);
      return true;
    }
  } catch (error) {
    console.error("Token refresh failed:", error);
  }
  return false;
}
```

### 3. Error Handling & Monitoring

#### Comprehensive Error Handling
```javascript
// Enhanced error handling for all API calls
async function safeApiCall(endpoint, options = {}) {
  try {
    const response = await apiCall(endpoint, options);
    
    if (!response.ok) {
      if (response.status === 401) {
        // Token expired - attempt refresh
        const refreshed = await refreshToken();
        if (refreshed) {
          // Retry the original request
          return await apiCall(endpoint, options);
        } else {
          // Redirect to login
          window.location.href = "/admin";
          throw new Error("Authentication required");
        }
      }
      throw new Error(`HTTP ${response.status}: ${response.statusText}`);
    }
    
    return await response.json();
  } catch (error) {
    console.error(`API call failed: ${endpoint}`, error);
    throw error;
  }
}
```

#### Monitoring & Logging
```javascript
// Production monitoring
function logApiCall(endpoint, status, duration) {
  if (process.env.NODE_ENV === 'production') {
    // Send logs to monitoring service
    fetch('/api/logs', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        endpoint,
        status,
        duration,
        timestamp: Date.now(),
        userAgent: navigator.userAgent
      })
    });
  }
}
```

## 🔧 Troubleshooting Guide

### Common Issues

#### 1. Authentication Failures
**Symptoms**: 401 errors, login loops
**Causes**: 
- Expired tokens
- Token conflicts between environments
- Incorrect credentials

**Solutions**:
```javascript
// Clear all tokens and start fresh
function clearAuth() {
  localStorage.removeItem("adminToken");
  localStorage.removeItem("adminToken_local");
  localStorage.removeItem("adminToken_production");
  document.cookie = "adminToken=; expires=Thu, 01 Jan 1970 00:00:00 UTC; path=/;";
  window.location.href = "/admin";
}
```

#### 2. Environment Switching Problems
**Symptoms**: Cannot switch between local and production
**Causes**:
- Platform detection logic issues
- Token storage conflicts
- BASE_URL configuration problems

**Solutions**:
```javascript
// Force environment switch with URL parameter
// Example: http://localhost:8081/admin?force_local=true
function handleUrlParameters() {
  const urlParams = new URLSearchParams(window.location.search);
  if (urlParams.get('force_local') === 'true') {
    localStorage.setItem("platform", "local");
    // Redirect to remove parameter
    window.location.href = window.location.pathname;
  }
}
```

#### 3. Chunk Upload Failures
**Symptoms**: 500 errors on APK upload
**Causes**:
- Missing authentication headers
- Invalid tokens
- Network issues

**Solutions**:
```javascript
// Enhanced chunk upload with retry logic
async function uploadChunkWithRetry(chunkData, maxRetries = 3) {
  for (let i = 0; i < maxRetries; i++) {
    try {
      const response = await uploadChunk(chunkData);
      if (response.success) return response;
    } catch (error) {
      if (i === maxRetries - 1) throw error;
      await new Promise(resolve => setTimeout(resolve, 1000 * (i + 1))); // Exponential backoff
    }
  }
}
```

### Debug Commands

#### Check Token Status
```javascript
// Debug token information
function debugToken() {
  console.log("=== Token Debug Info ===");
  console.log("Current token:", token);
  console.log("localStorage tokens:", {
    adminToken: localStorage.getItem("adminToken"),
    adminToken_local: localStorage.getItem("adminToken_local"),
    adminToken_production: localStorage.getItem("adminToken_production")
  });
  console.log("Cookie token:", document.cookie.match(/adminToken=([^;]+)/)?.[1]);
  console.log("Current platform:", localStorage.getItem("platform"));
  console.log("BASE_URL:", BASE_URL);
}
```

#### Check Environment Status
```javascript
// Debug environment configuration
function debugEnvironment() {
  console.log("=== Environment Debug Info ===");
  console.log("Location origin:", window.location.origin);
  console.log("Hostname:", window.location.hostname);
  console.log("Is production domain:", window.location.origin === PRODUCTION_URL);
  console.log("Is localhost:", window.location.hostname === "localhost");
  console.log("Current platform:", localStorage.getItem("platform"));
  console.log("BASE_URL:", BASE_URL);
}
```

## 📋 Best Practices

### 1. Token Security
- Use HTTPS in production
- Set appropriate cookie security flags
- Implement token expiration and refresh
- Avoid logging sensitive token information

### 2. Environment Management
- Use environment-specific configuration
- Implement proper fallback mechanisms
- Provide clear user feedback during switches
- Test all environment combinations

### 3. Error Handling
- Implement comprehensive error handling
- Provide user-friendly error messages
- Log errors for debugging
- Implement retry mechanisms for transient failures

### 4. Performance Optimization
- Use efficient token validation
- Implement caching where appropriate
- Optimize chunk upload performance
- Monitor API response times

This comprehensive guide should resolve the token management and environment switching issues you've encountered. The key is implementing environment-aware token storage and robust platform detection logic.