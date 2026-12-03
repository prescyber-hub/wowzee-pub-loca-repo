// Admin Service Worker for PWA functionality
// Cache version - increment this when updating static assets
const CACHE_VERSION = 'v1.1';
const CACHE_NAME = `loca-admin-${CACHE_VERSION}`;
const STATIC_CACHE = `loca-admin-static-${CACHE_VERSION}`;
const DYNAMIC_CACHE = `loca-admin-dynamic-${CACHE_VERSION}`;

// Static assets to cache
const STATIC_ASSETS = [
  '/admin_landing.html',
  '/dashboard.html',
  '/admin-manifest.json',
  '/24X24.png',
  '/48X48.png',
  '/192X192.png',
  '/dashboard.js'
];

// Install event - cache static assets
self.addEventListener('install', event => {
  console.log('Admin Service Worker installing...');
  event.waitUntil(
    caches.open(STATIC_CACHE)
      .then(cache => {
        console.log('Caching static assets...');
        return cache.addAll(STATIC_ASSETS);
      })
      .then(() => {
        console.log('Admin Service Worker installed successfully');
        return self.skipWaiting();
      })
      .catch(error => {
        console.error('Service Worker installation failed:', error);
      })
  );
});

// Activate event - clean up old caches
self.addEventListener('activate', event => {
  console.log('Admin Service Worker activating...');
  event.waitUntil(
    caches.keys().then(cacheNames => {
      return Promise.all(
        cacheNames.map(cacheName => {
          if (cacheName !== STATIC_CACHE && cacheName !== DYNAMIC_CACHE) {
            console.log('Deleting old cache:', cacheName);
            return caches.delete(cacheName);
          }
        })
      );
    })
    .then(() => {
      console.log('Admin Service Worker activated');
      return self.clients.claim();
    })
  );
});

// Fetch event - serve cached content when offline
self.addEventListener('fetch', event => {
  const { request } = event;
  const url = new URL(request.url);

  // NEVER cache API calls - they must always go to network for fresh data
  if (url.pathname.startsWith('/api/') ||
      url.pathname.startsWith('/admin/') ||
      url.pathname.startsWith('/device/') ||
      url.pathname.startsWith('/delivery/') ||
      url.pathname.startsWith('/health') ||
      url.pathname.startsWith('/login') ||
      url.pathname.startsWith('/verify-token')) {
    // API calls should always go to network - no caching
    return;
  }

  // For static assets, try cache first, then network
  event.respondWith(
    caches.match(request)
      .then(cachedResponse => {
        if (cachedResponse) {
          return cachedResponse;
        }

        return fetch(request)
          .then(response => {
            // Cache successful responses
            if (response.status === 200 && request.method === 'GET') {
              const responseClone = response.clone();
              caches.open(DYNAMIC_CACHE)
                .then(cache => cache.put(request, responseClone));
            }
            return response;
          })
          .catch(() => {
            // Return offline fallback for HTML pages
            if (request.headers.get('accept').includes('text/html')) {
              return caches.match('/admin_landing.html');
            }
            return new Response('Offline - Content unavailable', {
              status: 503,
              statusText: 'Service Unavailable'
            });
          });
      })
  );
});

// Background sync for offline actions
self.addEventListener('sync', event => {
  console.log('Background sync triggered:', event.tag);

  if (event.tag === 'admin-auth-sync') {
    event.waitUntil(syncAuthentication());
  }
});

// Push notifications (for security alerts)
self.addEventListener('push', event => {
  console.log('Push notification received:', event);

  const options = {
    body: event.data ? event.data.text() : 'Security alert from Loca Admin',
    icon: '/192X192.png',
    badge: '/48X48.png',
    vibrate: [200, 100, 200],
    data: {
      dateOfArrival: Date.now(),
      primaryKey: 1
    },
    actions: [
      {
        action: 'view',
        title: 'View Dashboard',
        icon: '/48X48.png'
      },
      {
        action: 'dismiss',
        title: 'Dismiss'
      }
    ]
  };

  event.waitUntil(
    self.registration.showNotification('Loca Admin Security Alert', options)
  );
});

// Notification click handler
self.addEventListener('notificationclick', event => {
  console.log('Notification clicked:', event);

  event.notification.close();

  if (event.action === 'view') {
    event.waitUntil(
      clients.openWindow('/dashboard.html')
    );
  }
});

// Message handler for communication with main thread
self.addEventListener('message', event => {
  console.log('Service Worker received message:', event.data);

  if (event.data && event.data.type === 'SKIP_WAITING') {
    self.skipWaiting();
  }

  if (event.data && event.data.type === 'CACHE_CLEANUP') {
    cleanupOldCaches();
  }
});

// Periodic cache cleanup
function cleanupOldCaches() {
  const maxAge = 24 * 60 * 60 * 1000; // 24 hours
  const now = Date.now();

  caches.open(DYNAMIC_CACHE)
    .then(cache => {
      return cache.keys().then(requests => {
        return Promise.all(
          requests.map(request => {
            return cache.match(request).then(response => {
              if (response) {
                const dateHeader = response.headers.get('date');
                if (dateHeader) {
                  const responseDate = new Date(dateHeader).getTime();
                  if (now - responseDate > maxAge) {
                    console.log('Removing expired cache entry:', request.url);
                    return cache.delete(request);
                  }
                }
              }
            });
          })
        );
      });
    })
    .catch(error => {
      console.error('Cache cleanup error:', error);
    });
}

// Sync authentication data when back online
function syncAuthentication() {
  console.log('Syncing authentication data...');

  // This would sync any pending authentication actions
  // For now, just log the sync attempt
  return Promise.resolve();
}

// Security monitoring
self.addEventListener('securitypolicyviolation', event => {
  console.warn('Content Security Policy violation:', event);
  // Report to monitoring service
});

// Periodic maintenance
setInterval(() => {
  cleanupOldCaches();
}, 60 * 60 * 1000); // Run every hour
