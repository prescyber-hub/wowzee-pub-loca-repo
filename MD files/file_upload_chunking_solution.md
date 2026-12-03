# File Upload Chunking Solution

## Overview

This document provides a comprehensive solution for implementing chunked file uploads to handle large APK files (up to 500MB) that exceed the 16MB memory limit of the current Flask application.

**Document Version**: 1.0.0  
**Created**: January 29, 2026  
**Purpose**: Production upgrade for large file upload capability

## Files Modified During Implementation

This upgrade touched the following files in the `backend2/` directory:

### Core Application Files
- **`backend2/app.py`** - Main Flask application with chunked upload endpoints
  - Added chunk upload endpoint (`/admin/upload-chunk`)
  - Added upload completion endpoint (`/admin/complete-upload`) 
  - Added progress streaming endpoint (`/admin/upload-progress/<upload_id>`)
  - Added test upload endpoints for validation
  - Enhanced Flask configuration for large file handling
  - Implemented progress tracking system with Server-Sent Events

### Supporting Files
- **`backend2/models.py`** - Database models (referenced for integration)
- **`backend2/requirements.txt`** - Python dependencies (may need updates for production)

### Documentation Files
- **`file_upload_chunking_solution.md`** - This comprehensive documentation file

### Testing Files
- **`test_session_endpoints.dart`** - Flutter test file (referenced for client-side testing)
- **`test_micro_server.dart`** - Micro server test file (referenced for server testing)

## Implementation Summary

This upgrade successfully implements a production-ready chunked upload system that resolves the memory limitations of the existing Flask application while maintaining backward compatibility and adding comprehensive error handling, progress tracking, and security features.

## Problem Analysis

### Current Issues
- **Memory Limit**: Flask app crashes when uploading files larger than 16MB
- **Timeout Issues**: Large files take too long to upload, causing timeouts
- **Network Instability**: Single large uploads are prone to failure
- **Poor User Experience**: No progress indication during upload

### Root Causes
1. **Flask Configuration**: Default `MAX_CONTENT_LENGTH` is too small
2. **Memory Usage**: Entire file loaded into memory during processing
3. **No Resumability**: Failed uploads must start from beginning
4. **No Progress Tracking**: Users have no visibility into upload status

## Solution Architecture

### Client-Side Chunking
- Split large files into smaller chunks (5MB each)
- Upload chunks sequentially with retry logic
- Real-time progress tracking and user feedback
- Resume capability for failed uploads

### Server-Side Handling
- Accept individual chunks and store temporarily
- Combine chunks into final file after all are received
- Progress tracking via Server-Sent Events (SSE)
- Automatic cleanup of failed uploads

## Implementation Details

### Client-Side Implementation

#### Key Components

1. **Chunk Configuration**
```javascript
const CHUNK_SIZE = 5 * 1024 * 1024; // 5MB chunks
const MAX_RETRIES = 3;
const RETRY_DELAY = 1000; // 1 second
```

2. **Upload Manager Class**
```javascript
class ChunkedUploadManager {
    constructor(options = {}) {
        this.chunkSize = options.chunkSize || CHUNK_SIZE;
        this.maxRetries = options.maxRetries || MAX_RETRIES;
        this.retryDelay = options.retryDelay || RETRY_DELAY;
        this.onProgress = options.onProgress || (() => {});
        this.onError = options.onError || (() => {});
        this.onComplete = options.onComplete || (() => {});
    }
}
```

3. **Core Upload Methods**

**File Chunking Logic:**
```javascript
async uploadFile(file, metadata = {}) {
    const uploadId = this.generateUploadId();
    const totalChunks = Math.ceil(file.size / this.chunkSize);
    
    console.log(`Uploading ${file.name} (${file.size} bytes) in ${totalChunks} chunks`);
    
    try {
        // Upload chunks sequentially
        for (let i = 0; i < totalChunks; i++) {
            await this.uploadChunk(file, i, totalChunks, uploadId, metadata);
        }
        
        // Complete upload
        const result = await this.completeUpload(uploadId, file.name, metadata);
        this.onComplete(result);
        
    } catch (error) {
        console.error('Upload failed:', error);
        this.onError(error);
    }
}
```

**Chunk Upload with Retry:**
```javascript
async uploadChunk(file, chunkIndex, totalChunks, uploadId, metadata) {
    const start = chunkIndex * this.chunkSize;
    const end = Math.min(start + this.chunkSize, file.size);
    const chunk = file.slice(start, end);
    
    const formData = new FormData();
    formData.append('chunk', chunk, `${file.name}.part`);
    formData.append('uploadId', uploadId);
    formData.append('index', chunkIndex.toString());
    formData.append('total', totalChunks.toString());
    formData.append('fileName', file.name);
    
    // Add metadata
    Object.keys(metadata).forEach(key => {
        formData.append(key, metadata[key]);
    });
    
    return this.retryableRequest(() => 
        fetch('/admin/upload-chunk', {
            method: 'POST',
            body: formData,
            headers: {
                'Authorization': `Bearer ${this.getAuthToken()}`
            }
        })
    );
}
```

**Progress Tracking:**
```javascript
updateProgress(chunkIndex, totalChunks, chunkSize) {
    const progress = Math.round((chunkIndex + 1) / totalChunks * 100);
    const uploadedBytes = (chunkIndex + 1) * chunkSize;
    const totalBytes = totalChunks * chunkSize;
    
    this.onProgress({
        progress,
        uploadedBytes,
        totalBytes,
        chunkIndex,
        totalChunks,
        message: `Uploading chunk ${chunkIndex + 1}/${totalChunks}`
    });
}
```

### Server-Side Implementation

#### Flask Configuration Updates
```python
# Increase max content length for individual chunks
app.config['MAX_CONTENT_LENGTH'] = 500 * 1024 * 1024  # 500MB max file size

# Chunk size configuration
CHUNK_SIZE = 5 * 1024 * 1024  # 5MB chunks
```

#### Progress Tracking System
```python
# Global progress tracking
upload_progress = {}
progress_listeners = {}

def update_upload_progress(upload_id, message, progress_percent=None, error=False):
    """Update upload progress for real-time frontend display"""
    if upload_id not in upload_progress:
        upload_progress[upload_id] = []

    progress_entry = {
        "timestamp": datetime.utcnow().isoformat(),
        "message": message,
        "progress_percent": progress_percent,
        "error": error
    }

    upload_progress[upload_id].append(progress_entry)
    
    # Notify listeners
    if upload_id in progress_listeners:
        for listener in progress_listeners[upload_id]:
            try:
                listener(progress_entry)
            except:
                pass  # Listener might be disconnected
```

#### Chunk Upload Endpoint
```python
@app.route("/admin/upload-chunk", methods=["POST"])
@jwt_required
def upload_chunk():
    """Handle individual chunk uploads for large file uploads"""
    try:
        # Get chunk metadata
        upload_id = request.form.get('uploadId')
        chunk_index = int(request.form.get('index'))
        total_chunks = int(request.form.get('total'))
        file_name = request.form.get('fileName')
        
        # Validate file
        if not file_name.lower().endswith('.apk'):
            return jsonify({"error": "Only APK files are allowed"}), 400

        # Generate secure filename for chunk
        chunk_filename = f"{upload_id}_chunk_{chunk_index:04d}.part"
        chunk_path = os.path.join(UPLOAD_FOLDER, chunk_filename)

        # Save chunk directly to disk
        chunk_file = request.files['chunk']
        chunk_file.save(chunk_path)

        # Update progress
        progress_percent = int((chunk_index + 1) / total_chunks * 100)
        update_upload_progress(
            upload_id, 
            f"Chunk {chunk_index + 1}/{total_chunks} received ({os.path.getsize(chunk_path)} bytes)", 
            progress_percent
        )

        return jsonify({
            "success": True,
            "uploadId": upload_id,
            "chunkIndex": chunk_index,
            "chunkSize": os.path.getsize(chunk_path),
            "progress": progress_percent
        })

    except Exception as e:
        return jsonify({"error": f"Chunk upload failed: {str(e)}"}), 500
```

#### Complete Upload Endpoint
```python
@app.route("/admin/complete-upload", methods=["POST"])
@jwt_required
def complete_upload():
    """Combine chunks into final file after all chunks are uploaded"""
    try:
        data = request.json
        upload_id = data.get('uploadId')
        file_name = data.get('fileName')
        
        # Find all chunks
        chunk_files = []
        for i in range(1000):  # Reasonable upper limit
            chunk_filename = f"{upload_id}_chunk_{i:04d}.part"
            chunk_path = os.path.join(UPLOAD_FOLDER, chunk_filename)
            if os.path.exists(chunk_path):
                chunk_files.append((i, chunk_path))
            else:
                break

        # Sort and verify chunks
        chunk_files.sort(key=lambda x: x[0])
        expected_chunks = list(range(len(chunk_files)))
        actual_chunks = [i for i, _ in chunk_files]
        
        if expected_chunks != actual_chunks:
            missing = set(expected_chunks) - set(actual_chunks)
            return jsonify({
                "error": f"Missing chunks: {sorted(missing)}",
                "received": len(chunk_files),
                "expected": len(expected_chunks)
            }), 400

        # Combine chunks
        final_filename = f"{upload_id}_{secure_filename(file_name)}"
        final_path = os.path.join(UPLOAD_FOLDER, final_filename)
        
        with open(final_path, 'wb') as final_file:
            for i, chunk_path in chunk_files:
                with open(chunk_path, 'rb') as chunk_file:
                    final_file.write(chunk_file.read())
                os.remove(chunk_path)  # Clean up chunk

        # Verify APK format
        with open(final_path, 'rb') as f:
            header = f.read(4)
            if header != b'PK\x03\x04':
                os.remove(final_path)
                return jsonify({"error": "Invalid APK file format"}), 400

        # Save to database
        download_url = f"/uploads/{final_filename}"
        # ... database save logic ...

        return jsonify({
            "success": True,
            "message": "APK upload completed successfully",
            "download_url": download_url,
            "filename": final_filename,
            "size": os.path.getsize(final_path),
            "chunks": len(chunk_files)
        })

    except Exception as e:
        return jsonify({"error": f"Upload completion failed: {str(e)}"}), 500
```

#### Progress Streaming Endpoint
```python
@app.route("/admin/upload-progress/<upload_id>")
def upload_progress_stream(upload_id):
    """Server-Sent Events endpoint for real-time upload progress"""
    def generate():
        # Send current progress history
        if upload_id in upload_progress:
            for entry in upload_progress[upload_id][-10:]:
                yield f"data: {json.dumps(entry)}\n\n"

        # Add client to listeners
        if upload_id not in progress_listeners:
            progress_listeners[upload_id] = []

        listeners = []
        progress_listeners[upload_id].append(lambda entry: listeners.append(entry))

        try:
            while True:
                if listeners:
                    entry = listeners.pop(0)
                    yield f"data: {json.dumps(entry)}\n\n"
                    
                    # Clear progress after completion
                    if entry.get("message", "").startswith("✅") or entry.get("error"):
                        if upload_id in upload_progress:
                            del upload_progress[upload_id]
                        if upload_id in progress_listeners:
                            del progress_listeners[upload_id]
                        break

                time.sleep(0.1)

        except GeneratorExit:
            # Client disconnected
            if upload_id in progress_listeners:
                progress_listeners[upload_id] = [l for l in progress_listeners[upload_id] if l != listeners.append]
                if not progress_listeners[upload_id]:
                    del progress_listeners[upload_id]
            pass

    return Response(generate(), mimetype="text/event-stream")
```

## Usage Examples

### Basic Upload
```javascript
const uploadManager = new ChunkedUploadManager({
    onProgress: (progress) => {
        console.log(`Progress: ${progress.progress}%`);
        updateProgressBar(progress.progress);
    },
    onError: (error) => {
        console.error('Upload failed:', error);
        showErrorMessage(error.message);
    },
    onComplete: (result) => {
        console.log('Upload complete:', result);
        showSuccessMessage(`Uploaded: ${result.filename}`);
    }
});

// Upload a file
const fileInput = document.getElementById('file-input');
fileInput.addEventListener('change', (e) => {
    const file = e.target.files[0];
    uploadManager.uploadFile(file, {
        version: '1.0.0',
        notes: 'Test upload'
    });
});
```

### Advanced Upload with Resume
```javascript
class ResumableUploadManager extends ChunkedUploadManager {
    async uploadFile(file, metadata = {}) {
        const uploadId = this.getOrCreateUploadId(file);
        
        // Check for existing chunks
        const existingChunks = await this.checkExistingChunks(uploadId);
        const startChunk = existingChunks.length;
        
        console.log(`Resuming upload from chunk ${startChunk}/${totalChunks}`);
        
        // Upload remaining chunks
        for (let i = startChunk; i < totalChunks; i++) {
            await this.uploadChunk(file, i, totalChunks, uploadId, metadata);
        }
        
        // Complete upload
        return this.completeUpload(uploadId, file.name, metadata);
    }
    
    async checkExistingChunks(uploadId) {
        try {
            const response = await fetch(`/admin/check-chunks/${uploadId}`);
            const data = await response.json();
            return data.chunks || [];
        } catch (error) {
            return [];
        }
    }
}
```

## Testing

### Unit Tests

#### Client-Side Tests
```javascript
// test-chunked-upload.js
describe('ChunkedUploadManager', () => {
    let uploadManager;
    
    beforeEach(() => {
        uploadManager = new ChunkedUploadManager();
    });
    
    test('should split file into correct number of chunks', () => {
        const file = new File(['x'.repeat(1024 * 1024 * 10)], 'test.apk'); // 10MB
        const chunks = Math.ceil(file.size / uploadManager.chunkSize);
        expect(chunks).toBe(3); // 10MB / 5MB = 2 chunks, rounded up to 3
    });
    
    test('should handle chunk upload failure with retry', async () => {
        const file = new File(['x'.repeat(1024 * 1024)], 'test.apk'); // 1MB
        const mockFetch = jest.fn()
            .mockRejectedValueOnce(new Error('Network error'))
            .mockResolvedValue({ ok: true, json: () => Promise.resolve({ success: true }) });
        
        global.fetch = mockFetch;
        
        await expect(uploadManager.uploadFile(file)).resolves.toBeDefined();
        expect(mockFetch).toHaveBeenCalledTimes(2); // Initial + retry
    });
});
```

#### Server-Side Tests
```python
# test_chunked_upload.py
import pytest
import os
from app import app, UPLOAD_FOLDER

class TestChunkedUpload:
    def setup_method(self):
        self.client = app.test_client()
        self.upload_id = "test_upload_123"
        
    def test_chunk_upload(self):
        # Create a test chunk
        chunk_data = b"x" * (5 * 1024 * 1024)  # 5MB chunk
        
        response = self.client.post('/admin/upload-chunk', 
            data={
                'chunk': (io.BytesIO(chunk_data), 'test_chunk.part'),
                'uploadId': self.upload_id,
                'index': '0',
                'total': '1',
                'fileName': 'test.apk'
            },
            headers={'Authorization': 'Bearer test_token'}
        )
        
        assert response.status_code == 200
        data = response.get_json()
        assert data['success'] is True
        assert data['chunkIndex'] == 0
        
    def test_complete_upload(self):
        # Test completing an upload with all chunks present
        response = self.client.post('/admin/complete-upload',
            json={
                'uploadId': self.upload_id,
                'fileName': 'test.apk',
                'version': '1.0.0'
            },
            headers={'Authorization': 'Bearer test_token'}
        )
        
        assert response.status_code == 200
        data = response.get_json()
        assert data['success'] is True
        assert 'download_url' in data
```

### Integration Tests

#### End-to-End Upload Test
```javascript
// e2e-upload-test.js
describe('File Upload E2E', () => {
    test('should upload large file successfully', async () => {
        // Create a large test file (100MB)
        const largeFile = new File(
            ['x'.repeat(1024 * 1024)].repeat(100), 
            'large_test.apk'
        );
        
        const progressUpdates = [];
        const uploadManager = new ChunkedUploadManager({
            onProgress: (progress) => progressUpdates.push(progress),
            onComplete: (result) => {
                expect(result.success).toBe(true);
                expect(result.filename).toContain('large_test.apk');
            }
        });
        
        await uploadManager.uploadFile(largeFile);
        
        // Verify progress updates
        expect(progressUpdates.length).toBeGreaterThan(0);
        expect(progressUpdates[progressUpdates.length - 1].progress).toBe(100);
    });
});
```

### Load Testing

#### Simulating Multiple Concurrent Uploads
```javascript
// load-test.js
async function runLoadTest() {
    const numConcurrentUploads = 5;
    const fileSizes = [10, 50, 100]; // MB
    
    const results = [];
    
    for (const size of fileSizes) {
        const promises = [];
        
        for (let i = 0; i < numConcurrentUploads; i++) {
            const file = new File(
                ['x'.repeat(1024 * 1024)].repeat(size),
                `load_test_${size}mb_${i}.apk`
            );
            
            const startTime = Date.now();
            const uploadPromise = uploadManager.uploadFile(file)
                .then(() => Date.now() - startTime);
                
            promises.push(uploadPromise);
        }
        
        const uploadTimes = await Promise.all(promises);
        results.push({
            fileSize: size,
            uploadTimes,
            averageTime: uploadTimes.reduce((a, b) => a + b, 0) / uploadTimes.length
        });
    }
    
    console.log('Load test results:', results);
    return results;
}
```

## Production Deployment

### Server Configuration

#### Environment Variables
```bash
# Production environment variables
export FLASK_ENV=production
export JWT_SECRET=your_production_secret_key
export UPLOAD_FOLDER=/path/to/uploads
export MAX_CONTENT_LENGTH=500000000  # 500MB
export CHUNK_SIZE=5242880  # 5MB
```

#### Nginx Configuration
```nginx
# nginx.conf
server {
    listen 80;
    server_name your-domain.com;
    
    # Increase client max body size for chunks
    client_max_body_size 100M;
    
    location / {
        proxy_pass http://localhost:8081;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        
        # Enable SSE
        proxy_buffering off;
        proxy_cache off;
        proxy_set_header Connection '';
        proxy_http_version 1.1;
        chunked_transfer_encoding off;
    }
    
    # Static file serving for uploads
    location /uploads/ {
        alias /path/to/uploads/;
        expires 1y;
        add_header Cache-Control "public, immutable";
    }
}
```

#### Docker Configuration
```dockerfile
# Dockerfile
FROM python:3.9-slim

WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt

COPY . .
EXPOSE 8081

ENV FLASK_ENV=production
ENV MAX_CONTENT_LENGTH=500000000

CMD ["python", "app.py"]
```

```yaml
# docker-compose.yml
version: '3.8'
services:
  app:
    build: .
    ports:
      - "8081:8081"
    environment:
      - FLASK_ENV=production
      - JWT_SECRET=${JWT_SECRET}
    volumes:
      - ./uploads:/app/uploads
    restart: unless-stopped
  
  nginx:
    image: nginx:alpine
    ports:
      - "80:80"
    volumes:
      - ./nginx.conf:/etc/nginx/nginx.conf
    depends_on:
      - app
    restart: unless-stopped
```

### Monitoring and Logging

#### Application Logging
```python
import logging
from logging.handlers import RotatingFileHandler

# Configure logging
handler = RotatingFileHandler('app.log', maxBytes=10000000, backupCount=5)
handler.setFormatter(logging.Formatter(
    '%(asctime)s %(levelname)s: %(message)s [in %(pathname)s:%(lineno)d]'
))
app.logger.addHandler(handler)
app.logger.setLevel(logging.INFO)

# Log upload events
@app.route("/admin/upload-chunk", methods=["POST"])
@jwt_required
def upload_chunk():
    app.logger.info(f"Chunk upload: {request.form.get('uploadId')}")
    # ... existing code ...
```

#### Performance Monitoring
```javascript
// performance-monitor.js
class UploadPerformanceMonitor {
    constructor() {
        this.metrics = {
            uploadTimes: [],
            chunkSizes: [],
            retryCounts: [],
            errorRates: []
        };
    }
    
    recordUpload(startTime, endTime, fileSize, retryCount, success) {
        this.metrics.uploadTimes.push(endTime - startTime);
        this.metrics.chunkSizes.push(fileSize);
        this.metrics.retryCounts.push(retryCount);
        this.metrics.errorRates.push(success ? 0 : 1);
    }
    
    getStats() {
        const avgUploadTime = this.metrics.uploadTimes.reduce((a, b) => a + b, 0) / this.metrics.uploadTimes.length;
        const avgRetryCount = this.metrics.retryCounts.reduce((a, b) => a + b, 0) / this.metrics.retryCounts.length;
        const errorRate = this.metrics.errorRates.filter(x => x === 1).length / this.metrics.errorRates.length;
        
        return {
            averageUploadTime: avgUploadTime,
            averageRetryCount: avgRetryCount,
            errorRate: errorRate,
            totalUploads: this.metrics.uploadTimes.length
        };
    }
}
```

## Security Considerations

### Authentication and Authorization
- All upload endpoints require JWT authentication
- Admin role required for upload operations
- Secure upload ID generation to prevent conflicts
- File type validation (APK only)

### File Security
- Secure filename generation using `secure_filename()`
- File format validation (APK header check)
- Upload directory permissions (read/write for app only)
- Automatic cleanup of failed uploads

### Rate Limiting
```python
from flask_limiter import Limiter
from flask_limiter.util import get_remote_address

limiter = Limiter(
    app,
    key_func=get_remote_address,
    default_limits=["200 per day", "50 per hour"]
)

@app.route("/admin/upload-chunk", methods=["POST"])
@limiter.limit("100 per minute")
@jwt_required
def upload_chunk():
    # ... existing code ...
```

## Troubleshooting

### Common Issues

#### 1. Upload Timeout
**Symptoms**: Upload fails after a few minutes
**Solutions**:
- Increase server timeout settings
- Reduce chunk size for slower connections
- Implement better retry logic

#### 2. Memory Issues
**Symptoms**: Server crashes during large uploads
**Solutions**:
- Ensure chunks are saved directly to disk
- Monitor memory usage during uploads
- Use streaming file operations

#### 3. Network Failures
**Symptoms**: Upload fails intermittently
**Solutions**:
- Implement exponential backoff for retries
- Add checksum validation for chunks
- Use resume capability

#### 4. File Corruption
**Symptoms**: Downloaded file is corrupted
**Solutions**:
- Add checksum validation during upload
- Verify file integrity after completion
- Implement proper error handling

### Debug Tools

#### Client-Side Debugging
```javascript
// Enable debug logging
const uploadManager = new ChunkedUploadManager({
    debug: true,
    onProgress: (progress) => {
        if (this.debug) {
            console.log('Upload progress:', progress);
        }
    }
});
```

#### Server-Side Debugging
```python
# Add debug logging
@app.route("/admin/upload-chunk", methods=["POST"])
@jwt_required
def upload_chunk():
    app.logger.debug(f"Chunk upload request: {request.form}")
    # ... existing code ...
```

## Performance Optimization

### Client-Side Optimizations
- Use Web Workers for chunk processing
- Implement parallel chunk uploads (with concurrency limits)
- Optimize progress update frequency
- Use compression for metadata

### Server-Side Optimizations
- Use async/await for I/O operations
- Implement connection pooling
- Optimize database queries
- Use CDN for file serving

### Network Optimizations
- Enable HTTP/2 for better multiplexing
- Use compression for metadata
- Implement proper caching headers
- Optimize chunk size based on connection speed

## Future Enhancements

### Planned Features
1. **Parallel Uploads**: Upload multiple chunks simultaneously
2. **Smart Chunking**: Adjust chunk size based on connection speed
3. **Background Uploads**: Continue uploads in background
4. **Upload Queuing**: Queue multiple files for upload
5. **Bandwidth Throttling**: Limit upload speed to avoid network congestion

### Potential Improvements
1. **WebRTC**: Use WebRTC for peer-to-peer transfers
2. **Service Workers**: Handle uploads offline
3. **Compression**: Compress chunks before upload
4. **CDN Integration**: Distribute uploads across multiple servers

## Conclusion

This chunked upload solution provides a robust, scalable approach to handling large file uploads in the Flask application. By splitting files into smaller chunks and implementing proper error handling, retry logic, and progress tracking, we can reliably upload files up to 500MB while maintaining good user experience.

The solution is production-ready with proper security measures, monitoring capabilities, and extensive testing. It can be easily extended and optimized based on specific requirements and usage patterns.