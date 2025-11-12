# Art Gallery Parser

AI-powered web scraper for extracting artwork information from art gallery websites using OpenAI's GPT models.

## 1. Static vs JS-Rendered Sites and Handling

The parser uses a **hybrid approach** to handle both static and JavaScript-rendered content:

- **Primary Method**: **Mechanize** for static HTML pages (fast and efficient)
- **Fallback Method**: **Playwright** for JavaScript-rendered content
- **Detection Logic**: If Mechanize returns content shorter than 1000 characters, the system automatically falls back to Playwright

**Target Sites Analysis**:
- **James Fuentes** (`jamesfuentes.com`): Static HTML - processed with Mechanize
- **56 Henry** (`56henry.nyc`): Static HTML - processed with Mechanize  
- **Guggenheim Museum** (`guggenheim.org`): Static HTML - processed with Mechanize

All three target sites are primarily static and work well with Mechanize, but Playwright is available as a fallback for any dynamic content.

## 2. ChatGPT (OpenAI API) Usage and Prompts

The system uses **OpenAI GPT-4o-mini** to convert messy HTML content into structured artwork metadata. Here are the exact prompts used:

### Image Extraction Prompt:
```
Extract all artwork images from this HTML content. Return only a JSON array of objects with 'url' and 'alt_text' fields. Focus on main artwork images, not thumbnails or navigation images. Ignore small icons, logos, or decorative images.

Site: {site_name}

HTML Content:
{content}
```

### Metadata Extraction Prompt:
```
Extract artwork information from this HTML content{show_context}. Return a JSON object with the following fields:
- artist: The artist's full name (Firstname Lastname format, highest priority for accuracy)
- title: The artwork title
- material: The material used (e.g., 'oil on canvas', 'mixed media', 'bronze')
- width: Width in centimeters as a float
- height: Height in centimeters as a float  
- year: Year created as an integer
- artist_confidence: Confidence in artist identification (0.0-1.0)
- work_confidence: Confidence in artwork identification (0.0-1.0)

IMPORTANT RULES:
- Convert all measurements to centimeters
- If data cannot be found, leave field empty (not 'N/A')
- Artist name correctness is the highest priority
- Focus on main artwork information, ignore generic gallery text
- Show type: {show_type}

Site: {site_name}

HTML Content:
{content}
```

**API Configuration**:
- Model: `gpt-4o-mini`
- Max Tokens: 4000
- Temperature: 0.1 (for consistent results)

## 3. Duplicate Handling

The system implements **comprehensive duplicate prevention** at multiple levels:

### Database Level:
- **SHA-1 Image Hashing**: Each downloaded image is hashed using SHA-1
- **Hash-based Deduplication**: Before saving to database, system checks if `image_hash` already exists
- **Skip Duplicates**: If duplicate hash found, artwork is skipped entirely

### File System Level:
- **Hash-based Filenames**: Images are saved with filenames based on their SHA-1 hash (e.g., `a1b2c3d4...jpg`)
- **File Existence Check**: Before downloading, system checks if file with same hash already exists
- **No Re-downloads**: Existing files are never re-downloaded

### Output Files Level:
- **Incremental Updates**: `metadata.json` files are loaded, updated with new entries, and deduplicated
- **Hash-based Uniqueness**: Output files use `uniq { |item| item['image_hash'] }` to remove duplicates
- **Preserve Existing Data**: Subsequent runs never overwrite existing metadata

**Result**: Each unique artwork appears exactly once across all storage systems.

## 4. Assumptions and Limitations

### Assumptions:
- **Gallery Structure**: Assumes galleries have consistent URL patterns for exhibitions
- **Image Quality**: Assumes main artwork images are larger than thumbnails/navigation images
- **Metadata Availability**: Assumes basic artwork information (artist, title, materials) is available in HTML
- **Network Stability**: Assumes stable internet connection for API calls and image downloads

### Limitations:
- **API Rate Limits**: Subject to OpenAI API rate limits and quotas
- **SSL Certificates**: Some sites may have SSL certificate issues (handled with verification disabled)
- **Dynamic Content**: Complex JavaScript-heavy sites may require manual Playwright configuration
- **Image Formats**: Currently only handles JPG images (other formats would need extension)
- **Language Support**: Optimized for English content (non-English sites may need prompt adjustments)
- **Measurement Units**: Assumes measurements can be converted to centimeters (some may be ambiguous)

### Error Handling:
- **Network Timeouts**: 30-second timeout for HTTP requests
- **API Failures**: Graceful degradation when OpenAI API is unavailable
- **Invalid URLs**: 404/500 errors are logged and skipped
- **Database Issues**: Connection retries and error logging

## Installation and Usage

### Requirements:
- Ruby 3.3+
- MariaDB/MySQL
- Node.js (for Playwright)
- OpenAI API key

### Quick Start:
```bash
# Install dependencies
bundle install
npm install

# Configure database and API key in config/config.yml
# Initialize database
ruby bin/run init_db

# Run parser
ruby bin/run art_gallery_parser
```

### Results:
- **Database**: Structured data in MariaDB tables
- **Files**: JSON metadata files in `scraped_files/` directory
- **Images**: Downloaded artwork images with hash-based filenames

**Total Parsed**: 62 unique artworks across 3 galleries (56 Henry: 46, Guggenheim: 7, James Fuentes: 9)# ai_products_parser
# ai_products_parser
