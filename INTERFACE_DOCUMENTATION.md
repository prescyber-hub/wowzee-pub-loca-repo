# Loca V6 Flutter Application Interface Documentation

This document provides a comprehensive overview of all interface components from page1.dart through page12.dart and the wallet interface in the Loca V6 Flutter application.

## Table of Contents

1. [Page1 - Main Interface](#page1---main-interface)
2. [Page2 - Setup Interface](#page2---setup-interface)
3. [Page3 - Wallet Interface](#page3---wallet-interface)
4. [Page4 - Item Details Interface](#page4---item-details-interface)
5. [Page5 - Listings Interface](#page5---listings-interface)
6. [Page8 - Customer Delivery Interface](#page8---customer-delivery-interface)
7. [Page10 - Tweaker Delivery Interface](#page10---tweaker-delivery-interface)
8. [Page12 - QR Scanner Interface](#page12---qr-scanner-interface)
9. [Wallet Interface](#wallet-interface)
10. [Shared Components](#shared-components)
11. [Interface Architecture](#interface-architecture)

---

## Page1 - Main Interface

**File**: `lib/page1.dart`

### Generalized Interface Component Architecture

Both Layer 1 (Cover) and Layer 2 (Cover-Topic-Listing) interfaces follow a consistent component structure:

```
General Interface Pattern
├── Dual Label System
│   ├── Primary Label: Main category/service name
│   └── Secondary Label: Sub-category or specific service type
├── Central Display Component
│   ├── Cover Image: High-resolution category/service image
│   ├── Content Area: Service information and details
│   └── Visual Hierarchy: Clear focus on central content
├── Bottom Navigation Stack
│   ├── Primary Action: Next/Select/Pay buttons
│   ├── Secondary Action: Context-specific actions
│   └── Button Configuration: 1:4 ratio (20%:80% width distribution)
└── State-Dependent Components
    ├── Layer 1: Session management, voting system, wallet integration
    └── Layer 2: Category-specific top navigation, location indicators
```

### Layer-Specific Components

#### Layer 1 (Cover Interface) Components
```
Layer 1: Cover Interface
├── Session Management Component
│   ├── Session State: Active/Expired/Pending
│   ├── Auto-refresh: 30-second intervals
│   └── Connection Monitoring: Real-time status indicators
├── Delivery Categories Component
│   ├── Private Delivery: X-products (Blue) - Premium service
│   ├── Public Delivery: Callback & Physical services
│   └── Entertainment Delivery: Movies & TV-Shows
├── Location Component
│   ├── GPS Coordinate Display
│   ├── Location Precision Indicator
│   └── Location Validation
├── Service Display Component
│   ├── Rotating Carousel: Service rotation
│   ├── Voting System: Up/down vote buttons per service
│   └── Service Information: Title, description, price
├── Navigation Component
│   ├── Top Button Group: Back, Location, Chain/Share
│   ├── Bottom CTA: Next/Select buttons
│   └── Wallet Integration: Balance display and status
└── State Management
    ├── Session State Tracking
    ├── Location State Validation
    └── Vote System State (single vote per user per item)
```

#### Layer 2 (Cover-Topic-Listing) Components
```
Layer 2: Cover-Topic-Listing Interface
├── Category-Specific Top Navigation
│   ├── Back Button: Return to Layer 1
│   ├── Context Button: Location/Share/Display based on category
│   └── Category Indicator: Visual confirmation of selected category
├── Service Type Selection Component
│   ├── Service Categories: Specific services within main category
│   ├── Service Information: Detailed descriptions and pricing
│   └── Service Rotation: Carousel or list navigation
├── Location Integration Component
│   ├── Location Status: Active/inactive location indicators
│   ├── Location Actions: Setup or display location information
│   └── Location Validation: Ensure location requirements are met
├── Action Buttons Component
│   ├── Next Button: Navigate between service types
│   ├── Select Button: Choose service and proceed to checkout
│   └── Context Actions: Category-specific functionality
└── State Management
    ├── Category State: Track selected category and services
    ├── Location State: Monitor location setup and validation
    └── Navigation State: Manage Layer 1 to Layer 2 transitions
```

### Purpose
Main landing page with delivery category selection and session management.

### Refactoring Documentation: Separation into Two Files

To better organize the codebase and separate concerns, the page1.dart interface can be refactored into two distinct files:

#### **File 1: page1_cover.dart**
**Purpose**: Handles Layer 1 (Cover Interface) with state-dependent components

**Key Components:**
- **Cover Listing Data Structure**: Native map data structure for delivery categories
- **Session Management**: Session state tracking and auto-refresh
- **Dual Label System**: Primary and secondary labels for categories
- **Central Display**: Cover images and category information
- **Bottom Navigation**: Next/Select buttons with wallet integration
- **State-Dependent Features**: Voting system, location validation, wallet integration

**Enhanced Cover Display Item Markup Structure:**
```dart
// Cover Display Item Markup Schema
// Format: [T-L:TOP-LEFT, T-L-Sub:TOP-LEFT-SUBSCRIPTION, *, C-C:CENTER-COVER]
static const List<Map<String, dynamic>> _coverListings = [
  // Callback Service
  {
    'T-L': 'Delivery',
    'T-L-Sub': 'Callback',
    'T-R': 'Real-time',
    'T-R-Sub': 'Communication',
    'B-L': 'Variable',
    'B-L-Sub': 'Per Session',
    'B-R': 'Active',
    'B-R-Sub': '24/7 Service',
    'C-C': Icons.video_call,
    'category': 'callback',
    'requires_location': true,
    'voting_enabled': true,
    'service_type': 'callback',
  },
  
  // Physical Service
  {
    'T-L': 'Delivery',
    'T-L-Sub': 'Physical',
    'T-R': 'Trackable',
    'T-R-Sub': 'Shipping',
    'B-L': 'Variable',
    'B-L-Sub': 'Based on Distance',
    'B-R': 'Active',
    'B-R-Sub': 'Flexible Scheduling',
    'C-C': Icons.move_location,
    'category': 'physical',
    'requires_location': true,
    'voting_enabled': true,
    'service_type': 'physical',
  },
  
  // Entertainment Service
  {
    'T-L': 'Delivery',
    'T-L-Sub': 'Entertainment',
    'T-R': 'HD Quality',
    'T-R-Sub': 'Streaming',
    'B-L': 'Variable',
    'B-L-Sub': 'Per Content',
    'B-R': 'Active',
    'B-R-Sub': 'Instant Access',
    'C-C': Icons.nest_display,
    'category': 'entertainment',
    'requires_location': false,
    'voting_enabled': false,
    'service_type': 'entertainment',
  },
  
  // Subscriptions Service
  {
    'T-L': 'Delivery',
    'T-L-Sub': 'Subscriptions',
    'T-R': 'Monthly',
    'T-R-Sub': 'Access',
    'B-L': 'Fixed',
    'B-L-Sub': 'Recurring',
    'B-R': 'Active',
    'B-R-Sub': 'Auto-renewal',
    'C-C': Icons.rss_feed,
    'category': 'subscriptions',
    'requires_location': false,
    'voting_enabled': false,
    'service_type': 'subscriptions',
  },
];
```

**Center Image Display Mapping:**
```dart
// Material Icon Mapping for Center Display
final Map<String, IconData> _centerIconMapping = {
  'callback': Icons.video_call,      // Video call icon for callback services
  'physical': Icons.move_location,   // Move location icon for physical delivery
  'entertainment': Icons.nest_display, // Nest display icon for entertainment
  'subscriptions': Icons.rss_feed,   // RSS feed icon for subscriptions
};
```

**Navigation Methods:**
```dart
// Enhanced navigation methods for Layer 1
void next() {
  setState(() {
    _currentIndex = (_currentIndex + 1) % _coverListings.length;
  });
  debugPrint("📍 NAVIGATION: Moving to next cover item: ${_coverListings[_currentIndex]['T-L-Sub']}");
}

void select() {
  final selectedCover = _coverListings[_currentIndex];
  debugPrint("📍 NAVIGATION: Selecting cover item: ${selectedCover['T-L-Sub']}");
  
  // Navigate to Layer 2 with specific category
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (context) => Layer2Page(
        category: selectedCover['category'],
        title: selectedCover['T-L-Sub'],
        services: _getServicesForCategory(selectedCover['service_type']),
      ),
    ),
  );
}

// Helper method to get services for each category
List<String> _getServicesForCategory(String serviceType) {
  switch (serviceType) {
    case 'callback':
      return ['Video Call', 'Voice Call', 'Text Chat'];
    case 'physical':
      return ['Same Day', 'Next Day', 'Express'];
    case 'entertainment':
      return ['Movies', 'TV Shows', 'Music'];
    case 'subscriptions':
      return ['Monthly', 'Quarterly', 'Annual'];
    default:
      return ['Service Unavailable'];
  }
}
```

**Cleaned Implementation Structure:**
```dart
class Page1Cover extends StatefulWidget {
  const Page1Cover({super.key});

  @override
  State<Page1Cover> createState() => _Page1CoverState();
}

class _Page1CoverState extends State<Page1Cover> {
  int _currentIndex = 0;
  String _sessionState = 'pending';
  
  // Enhanced cover listings with schema compliance
  static const List<Map<String, dynamic>> _coverListings = [
    // ... (complete listing as shown above)
  ];

  @override
  Widget build(BuildContext context) {
    final currentCover = _coverListings[_currentIndex];
    const orange = Color(0xFFEC5D10);

    return Scaffold(
      appBar: AppBar(
        leading: _buildStatusIcons(),
        title: const Text('Cover Interface'),
        actions: [
          // Wallet integration
          _buildWalletBalance(),
          _buildMicroServerStatus(),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final screenWidth = constraints.maxWidth;
            final dynamicPadding = screenWidth * 0.04;
            final imageSize = screenWidth * 0.8;

            return Column(
              children: [
                // Top section with structured labels
                Flexible(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: dynamicPadding, vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        // Left side: Primary and secondary labels
                        Flexible(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  currentCover['T-L'] ?? '',
                                  style: Theme.of(context).textTheme.headlineMedium,
                                ),
                              ),
                              const SizedBox(height: 4),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  currentCover['T-L-Sub'] ?? '',
                                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.black54),
                                ),
                              ),
                            ],
                          ),
                        ),
                        // Right side: Additional metadata
                        Flexible(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  currentCover['T-R'] ?? '',
                                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.orange),
                                ),
                              ),
                              const SizedBox(height: 2),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  currentCover['T-R-Sub'] ?? '',
                                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black45),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Main display area with material icon
                Expanded(
                  flex: 4,
                  child: Center(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: dynamicPadding),
                            child: SizedBox(
                              width: imageSize,
                              child: AspectRatio(
                                aspectRatio: 1,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(20.0),
                                    border: Border.all(color: orange, width: 9.0),
                                    boxShadow: const [
                                      BoxShadow(
                                        blurRadius: 14,
                                        spreadRadius: 1,
                                        offset: Offset(0, 8),
                                        color: Color(0x22000000),
                                      ),
                                    ],
                                  ),
                                  child: Center(
                                    child: Icon(
                                      currentCover['C-C'] as IconData,
                                      size: imageSize * 0.4,
                                      color: orange,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                      ),
                    ),
                  ),
                ),

                // Bottom CTA with structured information
                Flexible(
                  flex: 1,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: dynamicPadding, vertical: 8),
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: orange.withOpacity(0.3), width: 1.5),
                        borderRadius: BorderRadius.circular(12.0),
                      ),
                      child: Container(
                        decoration: BoxDecoration(
                          color: orange,
                          borderRadius: BorderRadius.circular(10.5),
                        ),
                        child: Row(
                          children: [
                            // Next Button
                            Expanded(
                              flex: 1,
                              child: ElevatedButton(
                                onPressed: next,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 18.0),
                                  shadowColor: Colors.transparent,
                                  elevation: 0,
                                ),
                                child: const Icon(Icons.arrow_forward, color: Colors.white),
                              ),
                            ),
                            Container(
                              width: 3.0,
                              height: 65.0,
                              color: Colors.white.withOpacity(0.9),
                              margin: const EdgeInsets.symmetric(horizontal: 2.0),
                            ),
                            // Select Button
                            Expanded(
                              flex: 4,
                              child: ElevatedButton(
                                onPressed: select,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 22.5),
                                  shadowColor: Colors.transparent,
                                  elevation: 0,
                                ),
                                child: Text(
                                  'Select',
                                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
```

**Key Methods:**
```dart
_nextOffer() // Navigate between delivery categories
_handleSelect() // Navigate to Layer 2 (page1_topic_listing.dart)
_loadSessionState() // Fetch session status from backend
_fetchLocation() // Get GPS coordinates (for delivery categories)
```

#### **File 2: page1_topic_listing.dart**
**Purpose**: Handles Layer 2 (Cover-Topic-Listing Interface) with category-specific navigation

**Key Components:**
- **Category-Specific Top Navigation**: Back, Location/Share/Display buttons
- **Service Type Selection**: Specific services within main category
- **Location Integration**: Location status and actions based on category
- **Action Buttons**: Next, Select, and context-specific actions
- **State Management**: Category state, location state, navigation state

**Navigation Logic:**
```dart
// Category-specific top button configuration
Widget buildTopButtonGroup() {
  switch (widget.category) {
    case 'private':
      // [Back, Location, Chain] - 3 buttons for location setup
      return _buildPrivateDeliveryButtons();
    case 'public':
      // [Back, Location, Share] - 3 buttons for public coordination
      return _buildPublicDeliveryButtons();
    case 'entertainment':
      // [Back, Display] - 2 buttons for entertainment content
      return _buildEntertainmentButtons();
  }
}
```

**Service Data Structure:**
```dart
// Service mapping for each category
final Map<String, List<String>> _categoryServices = {
  'private': ['Blue'],
  'public': ['Callback Services', 'Physical Services'],
  'entertainment': ['Movies', 'TV Shows'],
};
```

**Enhanced Service Data Structure with Metadata:**
```dart
// Comprehensive service data structure with detailed metadata
final Map<String, List<Map<String, dynamic>>> _enhancedCategoryServices = {
  'private': [
    {
      'service_name': 'Blue',
      'display_name': 'Premium X-Products',
      'description': 'Exclusive private delivery service for premium products',
      'icon': Icons.local_shipping,
      'color': Colors.blue,
      'requires_location': true,
      'price_range': '108 st',
      'estimated_time': '30 minutes',
      'availability': '24/7',
      'features': ['Priority handling', 'Discreet packaging', 'Direct delivery'],
    }
  ],
  'public': [
    {
      'service_name': 'callback_services',
      'display_name': 'Callback Services',
      'description': 'Real-time callback and communication services',
      'icon': Icons.call,
      'color': Colors.green,
      'requires_location': true,
      'price_range': 'Variable',
      'estimated_time': 'Instant',
      'availability': 'Business hours',
      'features': ['Live support', 'Multiple channels', 'Priority queue'],
    },
    {
      'service_name': 'physical_services',
      'display_name': 'Physical Services',
      'description': 'Physical delivery and handling services',
      'icon': Icons.local_shipping,
      'color': Colors.yellow,
      'requires_location': true,
      'price_range': 'Variable',
      'estimated_time': '1-3 days',
      'availability': '24/7',
      'features': ['Trackable', 'Insurance included', 'Flexible scheduling'],
    }
  ],
  'entertainment': [
    {
      'service_name': 'movies',
      'display_name': 'Movie Content',
      'description': 'Latest movies and entertainment content',
      'icon': Icons.movie,
      'color': Colors.purple,
      'requires_location': false,
      'price_range': 'Variable',
      'estimated_time': 'Instant',
      'availability': '24/7',
      'features': ['HD quality', 'Multiple formats', 'Offline access'],
    },
    {
      'service_name': 'tv_shows',
      'display_name': 'TV Shows',
      'description': 'Popular TV shows and series',
      'icon': Icons.tv,
      'color': Colors.orange,
      'requires_location': false,
      'price_range': 'Variable',
      'estimated_time': 'Instant',
      'availability': '24/7',
      'features': ['Latest episodes', 'Multiple seasons', 'Downloadable'],
    }
  ],
};
```

**Service Data Structure Benefits:**
- **Rich Metadata**: Each service includes comprehensive information
- **UI Configuration**: Icons, colors, and display properties
- **Business Logic**: Location requirements, pricing, availability
- **User Experience**: Features and descriptions for better UX
- **Extensibility**: Easy to add new services and categories

**Service Data Access Patterns:**
```dart
// Get services for a category
List<Map<String, dynamic>> getServicesForCategory(String category) {
  return _enhancedCategoryServices[category] ?? [];
}

// Get specific service by name
Map<String, dynamic>? getServiceByName(String category, String serviceName) {
  return _enhancedCategoryServices[category]
      ?.firstWhere((service) => service['service_name'] == serviceName, orElse: () => null);
}

// Filter services by requirements
List<Map<String, dynamic>> getServicesRequiringLocation(String category) {
  return _enhancedCategoryServices[category]
      ?.where((service) => service['requires_location'] == true)
      .toList() ?? [];
}
```

**Service State Management:**
```dart
// Service selection state
class ServiceSelectionState {
  String selectedCategory;
  String selectedService;
  Map<String, dynamic>? selectedServiceData;
  
  ServiceSelectionState({
    required this.selectedCategory,
    required this.selectedService,
    this.selectedServiceData,
  });
  
  bool get requiresLocation => selectedServiceData?['requires_location'] ?? false;
  String get displayName => selectedServiceData?['display_name'] ?? selectedService;
  Color get displayColor => selectedServiceData?['color'] ?? Colors.white;
}
```

#### **Navigation Flow Between Files**
```mermaid
graph TD
    A[page1_cover.dart] --> B[User selects category]
    B --> C[page1_topic_listing.dart]
    C --> D[Category-specific interface]
    D --> E[Service selection]
    E --> F[Proceed to checkout/operations]
```

#### **Correlation with Current page1.dart Structure**

The proposed page1_cover.dart schema directly correlates with the existing page1.dart implementation:

**1. Current Data Structure Mapping:**
```dart
// Current page1.dart structure
static const List<Map<String, dynamic>> _deliveryCategories = [
  {
    'title': 'Delivery',           // Maps to T-L: "Delivery"
    'subtitle': 'Private',         // Maps to T-L-Sub: "Private"
    'image': 'assets/images/del-x2.jpg',
    'price': '108 st',
    'description': 'Private X-products delivery service',
    'category': 'private',         // Maps to category for navigation
    'layer': 1,
    'subcategories': ['x-products'],
  },
  // ... more categories
];
```

**2. Proposed Enhanced Schema Correlation:**
```dart
// Enhanced page1_cover.dart schema
static const List<Map<String, dynamic>> _coverListings = [
  {
    'T-L': 'Delivery',              // Primary label (title)
    'T-L-Sub': 'Private',           // Secondary label (subtitle)
    'T-R': 'Premium',               // Additional metadata
    'T-R-Sub': 'X-Products',        // Additional metadata
    'B-L': '108 st',                // Price information
    'B-L-Sub': 'Delivery Fee',      // Price description
    'B-R': 'Active',                // Status indicator
    'B-R-Sub': '24/7 Service',      // Status description
    'C-C': Icons.local_shipping,    // Material icon for center display
    'category': 'private',
    'requires_location': true,
    'voting_enabled': true,
  },
  // ... more categories
];
```

**3. UI Component Correlation:**
- **Current**: Uses `current['title']` and `current['subtitle']` for display
- **Enhanced**: Uses structured `T-L` and `T-L-Sub` for consistent positioning
- **Current**: Shows image in center with text overlay
- **Enhanced**: Uses `C-C` material icon for cleaner center display

**4. Navigation Method Correlation:**
```dart
// Current implementation
void _nextOffer() {
  setState(() {
    _currentIndex = (_currentIndex + 1) % offers.length;
  });
}

void _handleSelect(int index) {
  final selectedOffer = offers[index];
  if (selectedOffer['category'] == 'private') {
    Navigator.push(context, MaterialPageRoute(builder: (context) => Layer2Page(...)));
  }
}

// Enhanced implementation (correlated)
void next() {
  setState(() {
    _currentIndex = (_currentIndex + 1) % _coverListings.length;
  });
}

void select() {
  final selectedCover = _coverListings[_currentIndex];
  Navigator.push(context, MaterialPageRoute(builder: (context) => 
    Layer2Page(category: selectedCover['category'], ...)));
}
```

**5. State Management Correlation:**
- **Current**: Uses `_currentIndex` to track selection
- **Enhanced**: Maintains same pattern with enhanced data structure
- **Current**: Session state affects navigation
- **Enhanced**: Session state validation integrated into cover selection

**6. Benefits of Enhanced Schema:**
- **Consistency**: Structured data format ensures uniform display
- **Extensibility**: Easy to add new metadata fields
- **Maintainability**: Clear mapping between data and UI components
- **Flexibility**: Material icons provide cleaner center display than images
- **Scalability**: Schema supports future category additions

#### **Benefits of Separation**
1. **Single Responsibility**: Each file handles one layer of navigation
2. **Maintainability**: Easier to update and modify specific layers
3. **Reusability**: Components can be reused across different contexts
4. **Testing**: Each layer can be tested independently
5. **Code Organization**: Clear separation of concerns between cover and topic listing

#### **Integration Points**
- **Data Passing**: Category and service information passed via constructor
- **State Sharing**: Session state and location data shared through providers
- **Navigation**: Clean navigation flow between the two layers
- **Consistent Styling**: Shared styling components for visual consistency

#### 5. **State Management**
- **Session State**: Tracks delivery availability
- **Location State**: Validates location setup
- **Vote System**: Single-vote per user per item

---

## Page2 - Setup Interface

**File**: `lib/page2.dart`

### Component Architecture
```
Page2: Setup Interface
├── Service Type Selection Component
│   ├── Delivery Service: Location-based activation
│   ├── Bluetooth Service: Device discovery and pairing
│   └── Streaming Service: Network IP address detection
├── Activation Control Component
│   ├── Toggle Switch: ON/OFF activation state
│   ├── Status Display: Ready/Not Ready indicators
│   └── Info Display: Service-specific status information
├── Device Information Component
│   ├── Location Display: GPS coordinates
│   ├── Bluetooth Display: Device scanning and selection
│   └── Network Display: IP address detection
├── Navigation Component
│   ├── Browse Button: Navigate to Page5 with activation context
│   └── Share Button: APK sharing functionality
└── State Management
    ├── Activation Status Tracking
    ├── Device Selection Storage
    └── Location Coordinate Storage
```

### Purpose
Device setup and activation for different service types.

### Key Components

#### 1. **Service Types**
- **Delivery**: Location-based activation
- **Bluetooth**: Device discovery and pairing
- **Streaming**: Network IP address detection

#### 2. **Activation System**
- **Location Activation**: GPS coordinate validation
- **Bluetooth Activation**: Device scanning and selection
- **Network Activation**: IP address detection

#### 3. **UI Features**
- **Switch Control**: Toggle activation state
- **Info Display**: Service-specific status information
- **Browse Button**: Navigate to Page5 with activation context
- **Share Button**: APK sharing functionality

#### 4. **Bluetooth Features**
```dart
_scanForDevices() // Discover nearby smartphones
_showSelectionConfirmation() // Validate device selection
_fetchBluetoothMacAddress() // Get device MAC address
```

#### 5. **State Management**
- **Activation Status**: Tracks setup completion
- **Device Selection**: Stores selected Bluetooth device
- **Location Storage**: Saves GPS coordinates

---

## Page3 - Wallet Interface

**File**: `lib/page3.dart`

### Component Architecture
```
Page3: Wallet Interface
├── Connection Status Component
│   ├── Connect Status: Green/Yellow/Red indicators
│   ├── Install Status: Backend installation status
│   └── Micro-server Status: Server connection status
├── Balance Display Component
│   ├── Token Balance: Real-time ST token display
│   ├── Wallet Icon: Visual wallet representation
│   └── Status Indicators: Connection and processing status
├── Transaction Processing Component
│   ├── Clipboard Integration: M-Pesa receipt parsing
│   ├── Process Button: Payment submission
│   └── Verification Timer: Payment status monitoring
├── Transaction List Component
│   ├── Scrollable List: Transaction history display
│   ├── Transaction Types: Credit/Debit/Drop
│   └── Status Display: Transaction completion status
└── Backend Integration
    ├── Chainz API: Token balance synchronization
    ├── Auto-refresh: 30-second wallet updates
    └── Error Handling: Network failure fallbacks
```

### Purpose
Payment processing and transaction management.

### Key Components

#### 1. **Payment Processing**
- **Clipboard Integration**: Parse M-Pesa receipts
- **Backend Verification**: Chainz integration for payment validation
- **Token Management**: ST (Stake) token transactions

#### 2. **Transaction Types**
- **Credit**: Token purchases and rewards
- **Debit**: Item purchases and service fees
- **Drop**: Delivery task completions

#### 3. **UI Features**
- **Transaction List**: Scrollable list with icons
- **Process Button**: Payment submission
- **Status Indicators**: Connection and processing status
- **Balance Display**: Real-time wallet balance

#### 4. **Key Methods**
```dart
processPayment() // Process clipboard payment
_startVerificationTimer() // Monitor payment status
_performCheckout() // Handle item purchases
```

#### 5. **Integration Features**
- **Chainz Backend**: Token balance synchronization
- **Auto-refresh**: 30-second wallet updates
- **Error Handling**: Network failure fallbacks

---

## Page4 - Item Details Interface

**File**: `lib/page4.dart`

### Component Architecture
```
Page4: Item Details Interface
├── Item Display Component
│   ├── Image Gallery: High-resolution item images
│   ├── Title Display: Item name and details
│   └── Price Information: ST token pricing
├── Responsive Layout Component
│   ├── Dynamic Padding: Screen size adaptation
│   ├── Proportional Spacing: Flexible layout sizing
│   └── Styling: Consistent visual presentation
├── Navigation Component
│   ├── Back Button: Return to listings
│   └── Proceed Button: Navigate to checkout flow
└── State Management
    ├── Item Selection Tracking
    └── Checkout Flow State
```

### Purpose
Detailed view of selected items before checkout.

### Key Components

#### 1. **Item Display**
- **Image Gallery**: High-resolution item images
- **Title/Description**: Item name and details
- **Price Information**: ST token pricing

#### 2. **UI Features**
- **Responsive Layout**: Adapts to screen size
- **Proportional Spacing**: Dynamic padding and sizing
- **Proceed Button**: Navigate to checkout flow

#### 3. **Navigation**
- **Back Navigation**: Return to listings
- **Checkout Flow**: Proceed to payment processing

---

## Page5 - Listings Interface

**File**: `lib/page5.dart`

### Component Architecture
```
Page5: Listings Interface
├── Service Categories Component
│   ├── Delivery Services: Blue, Green, Yellow, Red, Purple products
│   ├── Bluetooth Services: Send and Zapp operations
│   └── Streaming Services: Dynamic content listings
├── Carousel Display Component
│   ├── Rotating Carousel: Swipe between items
│   ├── Item Display: Service information and pricing
│   └── Navigation Controls: Next/Previous buttons
├── Bluetooth Operations Component
│   ├── Device Selection: Pre-selected from Page2
│   ├── BLE Communication: Real-time device interaction
│   └── Progress Animation: Visual feedback for operations
├── Transaction Processing Component
│   ├── Price Display: ST token pricing
│   ├── Checkout Flow: Payment processing integration
│   └── Status Indicators: Operation completion status
└── State Management
    ├── Item Selection Tracking
    ├── Device State Management
    └── Transaction Flow State
```

### Purpose
Service listings and Bluetooth operations.

### Key Components

#### 1. **Service Categories**
- **Delivery**: Blue, Green, Yellow, Red, Purple products
- **Bluetooth**: Send and Zapp operations
- **Streaming**: Dynamic content listings

#### 2. **Bluetooth Operations**
- **Device Selection**: Pre-selected from Page2
- **BLE Communication**: Real-time device interaction
- **Progress Animation**: Visual feedback for operations

#### 3. **UI Features**
- **Rotating Carousel**: Swipe between items
- **Price Display**: ST token pricing
- **Action Buttons**: Next, Previous, Select
- **Progress Dialogs**: Operation status

#### 4. **Key Methods**
```dart
_showProgressAnimation() // Display operation progress
_prepareZappMessage() // Create zap payload
_performCheckout() // Process transactions
```

#### 5. **State Management**
- **Item Selection**: Tracks current listing
- **Device State**: Bluetooth connection status
- **Transaction Flow**: Payment processing state

---

## Page8 - Customer Delivery Interface

**File**: `lib/page8.dart`

### Component Architecture
```
Page8: Customer Delivery Interface
├── Location Tracking Component
│   ├── GPS Coordinate Display: Real-time customer location
│   ├── Distance Calculation: Customer-tweaker proximity
│   └── Status Monitoring: Delivery progress updates
├── Retro Interface Component
│   ├── Grid Display: Tennis court-style tracking
│   ├── Animated Icons: Customer and tweaker positions
│   └── Zoom Controls: Auto-adjust based on distance
├── Communication Component
│   ├── Ping System: Customer-initiated contact
│   ├── Message Input: Text-based communication
│   └── Status Indicators: Connection and activity status
├── Zap Integration Component
│   ├── Zap Completion: Customer-side zap processing
│   ├── Status Monitoring: Real-time zap status
│   └── Reward Distribution: Token credit upon completion
└── State Management
    ├── Location State Tracking
    ├── Communication State Management
    └── Zap Completion State
```

### Purpose
Customer-side delivery tracking and management.

### Key Components

#### 1. **Delivery Management**
- **Location Tracking**: Real-time GPS coordinates
- **Distance Calculation**: Customer-tweaker proximity
- **Status Monitoring**: Delivery progress updates

#### 2. **Retro Interface**
- **Grid Display**: Tennis court-style tracking
- **Animated Icons**: Customer and tweaker positions
- **Zoom Controls**: Auto-adjust based on distance

#### 3. **Communication Features**
- **Ping System**: Customer-initiated contact
- **Message Input**: Text-based communication
- **Status Indicators**: Connection and activity status

#### 4. **Zap Integration**
- **Zap Completion**: Customer-side zap processing
- **Status Monitoring**: Real-time zap status
- **Reward Distribution**: Token credit upon completion

#### 5. **Key Methods**
```dart
_addLocation() // Set customer location
_sendPing() // Initiate customer contact
_handleZapCompletion() // Process zap completion
_pollZapStatus() // Monitor zap status
```

---

## Page10 - Tweaker Delivery Interface

**File**: `lib/page10.dart`

### Component Architecture
```
Page10: Tweaker Delivery Interface
├── Location Management Component
│   ├── Tweaker Position Tracking: Real-time location updates
│   ├── Customer Tracking: Real-time customer location
│   └── Distance Monitoring: Proximity-based updates
├── Interface Features Component
│   ├── Retro Display: Same grid system as Page8
│   ├── Role Reversal: Tweaker as "You", customer as target
│   └── Status Indicators: Delivery and zap status
├── Communication Component
│   ├── Ping Operations: Tweaker-initiated contact
│   ├── Zap Initiation: Start zap process
│   └── Accept Zap: Complete delivery process
├── State Management Component
│   ├── Zap Status: ready, pending, completed
│   ├── Location State: Active location updates
│   └── Delivery Completion: Final status tracking
└── Navigation Component
    ├── Handle Zap Button: Initiate zap from tweaker side
    └── Accept Zap Button: Complete zap process
```

### Purpose
Tweaker-side delivery management and tracking.

### Key Components

#### 1. **Tweaker Operations**
- **Location Management**: Tweaker position tracking
- **Customer Tracking**: Real-time customer location
- **Distance Monitoring**: Proximity-based updates

#### 2. **Interface Features**
- **Retro Display**: Same grid system as Page8
- **Role Reversal**: Tweaker as "You", customer as target
- **Status Indicators**: Delivery and zap status

#### 3. **Communication**
- **Ping Operations**: Tweaker-initiated contact
- **Zap Initiation**: Start zap process
- **Accept Zap**: Complete delivery process

#### 4. **Key Methods**
```dart
_handleZap() // Initiate zap from tweaker side
_acceptZap() // Complete zap process
_sendPing() // Send ping to customer
_startZapStatusMonitoring() // Monitor zap completion
```

#### 5. **State Management**
- **Zap Status**: ready, pending, completed
- **Location State**: Active location updates
- **Delivery Completion**: Final status tracking

---

## Page12 - QR Scanner Interface (General Purpose)

**File**: `lib/page12.dart`

### Component Architecture
```
Page12: QR Scanner Interface
├── Scanning Features Component
│   ├── Mobile Scanner: Real-time QR code detection
│   ├── Overlay Interface: Scanning frame with instructions
│   ├── Torch Control: Flashlight toggle
│   └── Camera Switch: Front/back camera selection
├── QR Code Processing Component
│   ├── QR Type Detection: APK Download, Share Verification, Regular QR
│   ├── Data Parsing: Extract QR code information
│   └── Result Processing: Handle different QR code types
├── Verification System Component
│   ├── Session Tokens: Secure sharing verification
│   ├── Server Communication: Real-time verification
│   └── Error Handling: Network and validation errors
├── UI Features Component
│   ├── Scanning Frame: Visual guide for QR alignment
│   ├── Status Messages: Real-time scanning feedback
│   └── Result Display: Scanned data presentation
└── State Management
    ├── Scanning State Tracking
    ├── QR Code Type Management
    └── Verification Status State
```

### Purpose
QR code scanning for APK sharing and verification.

### Key Components

#### 1. **Scanning Features**
- **Mobile Scanner**: Real-time QR code detection
- **Overlay Interface**: Scanning frame with instructions
- **Torch Control**: Flashlight toggle
- **Camera Switch**: Front/back camera selection

#### 2. **QR Code Types**
- **APK Download**: File sharing information
- **Share Verification**: Session-based verification
- **Regular QR**: Generic QR code data

#### 3. **Verification System**
- **Session Tokens**: Secure sharing verification
- **Server Communication**: Real-time verification
- **Error Handling**: Network and validation errors

#### 4. **UI Features**
- **Scanning Frame**: Visual guide for QR alignment
- **Status Messages**: Real-time scanning feedback
- **Result Display**: Scanned data presentation

---

## Wallet Interface

**File**: `lib/wallet.dart`

### Purpose
Centralized token management and transaction processing.

### Key Components

#### 1. **Singleton Architecture**
- **Instance Management**: Single wallet instance
- **State Notifications**: Change listeners
- **Auto-refresh**: 30-second balance updates

#### 2. **Transaction Types**
```dart
WalletTransaction {
  id: String
  type: String // deposit | purchase_token | item_purchase
  amount: double
  status: String
  timestamp: DateTime
}
```

#### 3. **Core Methods**
```dart
debit(amount, itemTitle) // Deduct tokens
credit(amount, itemTitle) // Add tokens
refreshWallet() // Sync with backend
addTransaction() // Log transaction
```

#### 4. **Backend Integration**
- **Chainz API**: Token balance synchronization
- **Device Registration**: Automatic device setup
- **Transaction History**: Complete audit trail

#### 5. **Error Handling**
- **Network Failures**: Graceful degradation
- **Auto-retry**: Exponential backoff for requests
- **Local Fallback**: Offline transaction logging

---

## SessionPage - P2P Session Management Interface

**File**: `lib/session_page.dart`

### Component Architecture
```
SessionPage: P2P Session Management Interface
├── Session State Display Component
│   ├── Active State (Ac): Can reactivate other devices
│   ├── Expired State (Ex): Waiting for reactivation
│   └── Pending State: Waiting for initial activation
├── P2P Activation Component
│   ├── Send Mode: Active users can reactivate expired devices
│   ├── Receive Mode: Expired devices wait for activation signals
│   └── Chain Mechanism: 7-day activation transfer between devices
├── Device Discovery Component
│   ├── UDP Broadcasting: Discover devices on local network
│   ├── Device Selection Modal: Choose device to reactivate
│   └── Status Indicators: Session status and days remaining
├── Animation System Component
│   ├── Morphing Text: Alternating "activate"/"inactive" display
│   ├── Pulse Animation: Visual feedback for waiting states
│   └── Fade/Slide Transitions: Smooth state changes
└── State Management
    ├── Discovery State: Scanning status and found devices
    ├── Selection State: Selected device for reactivation
    └── Activation State: P2P activation progress tracking
```

### Purpose
P2P (Peer-to-Peer) session management for device activation chaining without backend dependency.

### Key Components

#### 1. **Session States**
- **Active (Ac)**: User can send activation to expired devices
- **Expired (Ex)**: User needs to receive activation from active device
- **Pending**: New device waiting for initial activation

#### 2. **P2P Activation System**
- **Send Mode (Active Users)**: Discover and reactivate nearby expired devices
- **Receive Mode (Expired Users)**: Wait for activation signal from active devices
- **Chain Mechanism**: Active device grants 7 days to expired device

#### 3. **Device Discovery**
- **UDP Broadcasting**: Port 8441 for network discovery
- **Network Scanning**: Scan subnet for micro-server devices
- **Device Selection Modal**: List view of discovered devices

#### 4. **UI Features**
- **Status Card**: Visual session status with icon and color
- **Morphing Text**: Animated "activate"/"inactive" display
- **Device Modal**: Select device to reactivate with details
- **Progress Indicators**: Scanning and activation progress

#### 5. **Key Methods**
```dart
_initiateP2PScanning() // Start UDP network discovery
_scanUDPNetworkForDevices() // Scan subnet for devices
_sendP2PReactivation(NearbyDevice device) // Send activation signal
_showDeviceSelectionModal() // Display device selection UI
```

#### 6. **Session Durations**
- **First Activation**: 15 days
- **Re-activation**: 7 days
- **Transaction Extension**: 10 days per transaction

---

## QRScannerPage - QR Code Scanning Interface

**File**: `lib/qr_scanner_page.dart`

### Component Architecture
```
QRScannerPage: QR Code Scanning Interface
├── Camera Scanning Component
│   ├── Mobile Scanner: Real-time QR detection
│   ├── Torch Control: Flashlight toggle
│   └── Camera Switch: Front/back camera selection
├── QR Code Processing Component
│   ├── URL Detection: Check for APK download URLs
│   ├── Server Connection Test: Verify server availability
│   └── APK Download: Automatic file download
├── Visual Overlay Component
│   ├── Gradient Overlay: Darkened edges for focus
│   ├── Instruction Card: Scanning guidance
│   └── Status Message: Real-time feedback
├── APK Installation Component
│   ├── File Storage: Save to downloads directory
│   ├── Auto-Install: Trigger APK installation
│   └── Success Dialog: Installation confirmation
└── State Management
    ├── Processing State: Prevent multiple scans
    ├── Status Message State: User feedback
    └── Download Progress State: Transfer tracking
```

### Purpose
QR code scanning for APK download and installation from peer devices.

### Key Components

#### 1. **Scanning Features**
- **Mobile Scanner Controller**: Real-time QR code detection
- **Torch Toggle**: Flashlight on/off for low-light scanning
- **Camera Switch**: Toggle between front and back cameras

#### 2. **QR Code Types Supported**
- **APK Download URLs**: Contains `/download-apk` or `loca` keywords
- **Server URLs**: Direct IP:port combinations
- **Network Sharing**: URLs from ShareHandler page

#### 3. **Download Process**
```dart
_onDetect(BarcodeCapture capture) // Handle detected QR code
_processScannedCode(String url) // Validate and connect to server
_downloadAPK(String baseUrl) // Download APK file
```

#### 4. **UI Features**
- **Gradient Overlay**: Visual focus on scanning area
- **Instruction Panel**: Top-positioned scanning guide
- **Status Panel**: Bottom-positioned status messages
- **Processing Overlay**: Loading indicator during operations

#### 5. **File Handling**
- **Storage Location**: External storage Download directory
- **File Naming**: `loca_v6_{timestamp}.apk`
- **Auto-Install**: Uses `open_file` package for installation

---

## CheckoutPage3 - Payment Checkout Interface

**File**: `lib/checkout_page3.dart`

### Component Architecture
```
CheckoutPage3: Payment Checkout Interface
├── Item Display Component
│   ├── Item Title: Product/service name
│   ├── Item Description: Detailed description (optional)
│   ├── Item Image: Network image with error handling
│   └── Price Display: ST token price
├── Payment QR Component
│   ├── QR Generation: Payment details encoded
│   ├── Payment Info: Amount and recipient phone
│   └── Visual Display: Centered QR code
├── M-Pesa Receipt Component
│   ├── Phone Inputs: Sender and receiver numbers
│   ├── Reference Input: Paste M-Pesa confirmation
│   ├── Receipt Parsing: NLU-based extraction
│   └── Validation: Amount and format verification
├── Receipt Display Component
│   ├── Parse Status: Success/failure indicator
│   ├── Receipt Details: Transaction ID, amount, timestamp
│   ├── Confidence Score: NLU parsing confidence
│   └── Dual Receipts: Payer and receiver versions
└── State Management
    ├── Parsing State: Processing indicator
    ├── Error State: Validation errors
    └── Receipt State: Parsed receipt data
```

### Purpose
M-Pesa payment processing with receipt parsing and verification for checkout flow.

### Key Components

#### 1. **Item Information Display**
- **Title**: Item name from passed item map
- **Description**: Optional item description (max 3 lines)
- **Image**: Centered network image with placeholder
- **Price**: ST token price display

#### 2. **Payment QR Code**
- **Data Format**: "Pay KSH {amount} to {phone} for {item}"
- **QR Version**: Auto-sized based on data
- **Size**: 200x200 pixels

#### 3. **M-Pesa Receipt Processing**
```dart
_parseReceipt(rawText, senderPhone, receiverPhone, expectedAmount)
// NLU-based receipt parsing
_isValidKenyanPhone(String phone)
// Validates 07XXXXXXXX or 2547XXXXXXXX format
_showReceiptDialog(String message, String title)
// Display parsed receipt details
```

#### 4. **Receipt Data Structure**
```dart
MpesaReceipt {
  id: String
  txnId: String
  amount: double
  senderPhone: String
  receiverPhone: String
  timestamp: DateTime
  nluConfidence: Map<String, double>
}
```

#### 5. **Navigation Flow**
- **From**: Page5 (item selection) or other listing pages
- **To**: Page3 (verification monitoring) after successful parsing
- **Data Passed**: Enhanced item map with receipt ID and transaction details

#### 6. **Phone Input Format**
- **Prefix**: "254" displayed as prefix text
- **Input Length**: 9 digits (without prefix)
- **Validation**: Kenyan phone number format (07XXXXXXXX)

---

## Services Layer

### 1. **SessionManager Service**
**File**: `lib/services/session_manager.dart`

#### Purpose
Local SQLite-based session lifecycle management with P2P activation support.

#### Component Architecture
```
SessionManager: Session Lifecycle Service
├── Database Component
│   ├── active_sessions table: Stores session data
│   ├── session_id: Unique session identifier
│   ├── session_state: Active/Expired/Pending status
│   ├── created_at: Session creation timestamp
│   └── expires_at: Session expiration timestamp
├── Session State Management Component
│   ├── Session Creation: Initialize new sessions
│   ├── Session Validation: Check session status and expiration
│   ├── Session Renewal: Extend session duration
│   └── Session Cleanup: Remove expired sessions
├── P2P Activation Component
│   ├── Device Discovery: Find nearby devices for activation
│   ├── Activation Request: Send activation signals to other devices
│   ├── Activation Response: Handle incoming activation requests
│   └── Chain Management: Track activation chains between devices
├── State Monitoring Component
│   ├── Auto-refresh: 30-second session status updates
│   ├── Expiration Tracking: Monitor session expiration times
│   ├── Status Broadcasting: Notify UI components of state changes
│   └── Error Handling: Handle session management failures
└── Integration Component
    ├── Backend Synchronization: Sync with server-side session data
    ├── Local Storage: SQLite database operations
    ├── P2P Communication: UDP-based device discovery and activation
    └── UI Integration: Provide session state to UI components
```

#### Key Methods
```dart
getSessionState() // Get current session status
createSession() // Initialize new session
validateSession() // Check session validity
renewSession() // Extend session duration
discoverDevices() // Find nearby devices for P2P activation
sendActivationRequest() // Send activation to another device
handleActivationResponse() // Process incoming activation
```

#### Session States
- **Active (Ac)**: Session is valid and functional
- **Expired (Ex)**: Session has expired, needs reactivation
- **Pending**: Session not yet initialized

#### P2P Activation Features
- **Device Discovery**: UDP broadcasting on port 8441
- **Activation Chains**: 7-day activation transfer between devices
- **Status Monitoring**: Real-time activation status tracking
- **Error Recovery**: Automatic retry mechanisms for failed activations

#### **Main Application Flow**
```mermaid
graph TD
    A[Page1: Main Interface] --> B[Page2: Setup Interface]
    B --> C[Page5: Listings Interface]
    C --> D[Page3: Wallet Interface]
    A --> E[Layer2Page: Category Selection]
    E --> C
    C --> F[Page8: Customer Delivery]
    C --> G[Page10: Tweaker Delivery]
    F --> H[Page12: QR Scanner]
    G --> H
    D --> I[CheckoutPage3: Checkout Flow]
    I --> D
    A --> J[ShareHandler: APK Sharing]
    A --> K[QRScannerPage: QR Scanning]
```

#### **Delivery Flow - Customer Journey**
```mermaid
graph TD
    A[Page1: Main Interface] --> B[Select Delivery Category]
    B --> C[Page2: Setup - Location Activation]
    C --> D[Page5: Browse Delivery Items]
    D --> E[Page3: Payment Processing]
    E --> F[Page8: Customer Delivery Tracking]
    F --> G[Location Sharing]
    G --> H[Ping System]
    H --> I[Zap Completion]
    I --> J[Delivery Complete]
```

#### **Delivery Flow - Tweaker Journey**
```mermaid
graph TD
    A[Page1: Main Interface] --> B[Select Delivery Category]
    B --> C[Page2: Setup - Location Activation]
    C --> D[Page5: Browse Delivery Items]
    D --> E[Page3: Payment Processing]
    E --> F[Page10: Tweaker Delivery Management]
    F --> G[Location Updates]
    G --> H[Ping Operations]
    H --> I[Zap Initiation]
    I --> J[Accept Zap]
    J --> K[Delivery Complete]
```

#### **Bluetooth Operations Flow**
```mermaid
graph TD
    A[Page2: Setup - Bluetooth Activation] --> B[Device Discovery]
    B --> C[Device Selection]
    C --> D[Page5: Bluetooth Operations]
    D --> E[Send Operation]
    D --> F[Zapp Operation]
    E --> G[Progress Animation]
    F --> G
    G --> H[Page3: Transaction Processing]
```

#### **QR Scanner Flow**
```mermaid
graph TD
    A[Page12: QR Scanner] --> B[Scan QR Code]
    B --> C{QR Type Check}
    C -->|APK Download| D[Download APK]
    C -->|Share Verification| E[Session Verification]
    C -->|Regular QR| F[Display Data]
    E --> G[Server Communication]
    G --> H[Verification Result]
    H --> I[Success/Failure]
```

#### **Wallet Flow**
```mermaid
graph TD
    A[Page3: Wallet Interface] --> B[Transaction List]
    B --> C[Process Payment]
    C --> D[Clipboard Integration]
    D --> E[Backend Verification]
    E --> F{Verification Status}
    F -->|Success| G[Token Credit]
    F -->|Pending| H[Start Timer]
    F -->|Failed| I[Error Handling]
    H --> J[Periodic Check]
    J --> F
    G --> K[Refresh Wallet]
    K --> L[Update UI]
```

#### **Session Management Flow**
```mermaid
graph TD
    A[Page1: Session Check] --> B{Session Status}
    B -->|Active| C[Enable Full Features]
    B -->|Expired| D[Show Limited Options]
    B -->|Pending| E[Show Setup Required]
    C --> F[Auto-refresh Timer]
    D --> G[Redirect to Setup]
    E --> G
    F --> B
    G --> H[Page2: Setup]
    H --> A
```

### 2. **State Management**
- **Local State**: Page-specific state management
- **Global State**: Wallet and session management
- **Persistence**: SharedPreferences for critical data

### 3. **Backend Integration**
- **REST API**: HTTP-based backend communication
- **Real-time Updates**: Polling for status changes
- **Error Handling**: Network failure resilience

### 4. **UI Consistency**
- **Color Scheme**: Orange (#FFEC5D10) primary color
- **Button Styles**: Consistent rounded button design
- **Spacing**: Dynamic padding based on screen size
- **Typography**: FittedBox for responsive text scaling

### 5. **Security Features**
- **Session Management**: Token-based authentication
- **Device Registration**: Unique device identification
- **Payment Validation**: Backend payment verification

---

## Technical Specifications

### 1. **Dependencies**
- **Flutter**: 3.0+
- **HTTP**: Network communication
- **Geolocator**: GPS functionality
- **Flutter Reactive BLE**: Bluetooth operations
- **Mobile Scanner**: QR code scanning

### 2. **Performance Optimizations**
- **Lazy Loading**: On-demand data fetching
- **Caching**: Local data persistence
- **Threading**: Background processing for heavy operations
- **Memory Management**: Proper disposal of resources

### 3. **Platform Support**
- **Android**: Full feature support
- **iOS**: Limited Bluetooth functionality
- **Web**: QR scanning and basic operations

This documentation provides a comprehensive overview of the Loca V6 Flutter application's interface architecture, enabling developers to understand, maintain, and extend the application effectively.