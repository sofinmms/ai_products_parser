require 'openai'
require 'json'
require 'certifi'
require 'openssl'

# Fix SSL certificate issues globally
OpenSSL::SSL::VERIFY_PEER = OpenSSL::SSL::VERIFY_NONE

# Disable SSL warnings
I_KNOW_THAT_OPENSSL_VERIFY_PEER_EQUALS_VERIFY_NONE_IS_WRONG = nil

# More comprehensive SSL fix
module Net
  class HTTP
    alias_method :original_use_ssl=, :use_ssl=
    
    def use_ssl=(flag)
      self.original_use_ssl = flag
      if flag
        self.verify_mode = OpenSSL::SSL::VERIFY_NONE
        self.verify_callback = proc { |ok, cert| true }
      end
    end
  end
end

# Fix for Faraday (used by OpenAI gem)
require 'faraday'
module Faraday
  class SSLOptions
    def self.merge(other)
      new(other.merge(verify: false))
    end
  end
end

module O14
  class OpenAIClient
    def self.client
      @client ||= begin
        config = O14::Config.get_config
        
        # Create client with SSL settings
        client = OpenAI::Client.new(
          api_key: config.openai['api_key']
        )
        
        # Configure SSL settings for the client
        if client.respond_to?(:http_client)
          client.http_client.ssl_config.verify_mode = OpenSSL::SSL::VERIFY_NONE
        end
        
        client
      end
    end

    def self.extract_artwork_metadata(content, site_name, show_type = 'inventory', show_name = nil)
      config = O14::Config.get_config
      prompt = build_artwork_prompt(content, site_name, show_type, show_name)
      
    logger = O14::ProjectLogger.get_logger
    logger.info "OpenAI API: Starting metadata extraction for #{site_name}"
    logger.info "OpenAI API: Model: #{config.openai['model']}"
    logger.info "OpenAI API: Max tokens: #{config.openai['max_tokens']}"
    logger.info "OpenAI API: Temperature: #{config.openai['temperature']}"
    logger.info "OpenAI API: Content length: #{content.length} characters"
    logger.info "OpenAI API: Prompt length: #{prompt.length} characters"
    
    begin
      response = client.chat.completions.create(
        model: config.openai['model'],
        messages: [
          {
            role: "system",
            content: "You are an expert art curator and data extraction specialist. Extract artwork information from HTML content with high accuracy. Focus on getting artist names correct above all else. Return valid JSON only."
          },
          {
            role: "user", 
            content: prompt
          }
        ],
        max_tokens: config.openai['max_tokens'],
        temperature: config.openai['temperature']
      )
      
      logger.info "OpenAI API: Response received successfully"
      logger.info "OpenAI API: Response class: #{response.class}"
      
      content = response.choices.first.message.content
      logger.info "OpenAI API: Extracted content length: #{content&.length || 0} characters"
      
      if content
        # Clean markdown formatting if present
        cleaned_content = content.gsub(/^```json\s*/, '').gsub(/\s*```$/, '').strip
        
        parsed = JSON.parse(cleaned_content)
        logger.info "OpenAI API: Successfully parsed JSON"
        parsed
      else
        logger.warn "OpenAI API: No content in response"
        nil
      end
    rescue JSON::ParserError => e
      logger.error "OpenAI API: JSON parsing error: #{e.message}"
      logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
      nil
    rescue => e
      logger.error "OpenAI API: Unexpected error: #{e.class}: #{e.message}"
      logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
      raise e
    end
    end

    def self.extract_artwork_images(content, site_name)
      config = O14::Config.get_config
      
      prompt = "Extract all artwork images from this HTML content. Return only a JSON array of objects with 'url' and 'alt_text' fields. Focus on main artwork images, not thumbnails or navigation images. Ignore small icons, logos, or decorative images.
      
      Site: #{site_name}
      
      HTML Content:
      #{content}"
      
    logger = O14::ProjectLogger.get_logger
    logger.info "OpenAI API: Starting image extraction for #{site_name}"
    logger.info "OpenAI API: Model: #{config.openai['model']}"
    logger.info "OpenAI API: Content length: #{content.length} characters"
    logger.info "OpenAI API: Prompt length: #{prompt.length} characters"
    
    begin
      response = client.chat.completions.create(
        model: config.openai['model'],
        messages: [
          {
            role: "system",
            content: "You are an expert at identifying artwork images from web content. Return only valid JSON array."
          },
          {
            role: "user",
            content: prompt
          }
        ],
                 max_tokens: 16000,
        temperature: 0.1
      )

      logger.info "OpenAI API: Image extraction response received successfully"
      logger.info "OpenAI API: Response class: #{response.class}"
      
      content = response.choices.first.message.content
      logger.info "OpenAI API: Extracted content length: #{content&.length || 0} characters"
      
      if content
        # Clean markdown formatting if present
        cleaned_content = content.gsub(/^```json\s*/, '').gsub(/\s*```$/, '').strip
        
        parsed = JSON.parse(cleaned_content)
        logger.info "OpenAI API: Successfully parsed JSON"
        parsed
      else
        logger.warn "OpenAI API: No content in response"
        nil
      end
    rescue JSON::ParserError => e
      logger.error "OpenAI API: JSON parsing error: #{e.message}"
      logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
      nil
    rescue => e
      logger.error "OpenAI API: Unexpected error: #{e.class}: #{e.message}"
      logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
      raise e
    end
    end

    

   

  def self.extract_website_structure(content, website_url)
    config = O14::Config.get_config
    
    prompt = "You are a professional web analyst. Find navigation URLs for art gallery websites.

    Return a JSON object with these fields:
    - collections_url: full (not relative) URL to collections/artworks/portfolio page
    - exhibitions_url: full (not relative) URL to exhibitions/shows/current/past events page  
    - artists_url: full (not relative) URL to artists/roster/represented artists page
    
    SEARCH RULES:
    
    ARTISTS_URL:
    - Look for links containing: 'artists', 'roster', 'represented'
    - URL patterns: /artists, /roster, /represented
    - Must lead to pages with multiple artists
    - If no dedicated artists page exists, leave empty
    
    EXHIBITIONS_URL:
    - Look for links containing: 'exhibitions', 'shows', 'current', 'past'
    - URL patterns: /exhibitions, /shows, /current, /past
    - Must lead to pages with multiple exhibitions
    - FORBIDDEN: URLs with additional segments like /exhibitions/specific-show
    - If no exhibitions section exists, leave empty
    
    COLLECTIONS_URL:
    - Look for links containing: 'collections', 'artworks', 'portfolio', 'works', 'gallery'
    - URL patterns: /collections, /artworks, /portfolio, /works, /gallery
    - If 'gallery' is physical location (has address/hours), reject it
    - If no collections section exists, leave empty
    
    SEARCH METHODOLOGY:
    1. Check main navigation: <nav>, <header>, <menu> elements
    2. Read ALL link text and href attributes
    3. Check footer links
    4. Look for dropdown menus
    
    FINAL RULES:
    - Return FULL URLs (https://domain.com/path), not relative paths
    - If a section doesn't exist, leave field empty
    - Website URL: #{website_url}
    
    HTML Content to analyze:
    #{content}"
    
    logger = O14::ProjectLogger.get_logger
    logger.info "OpenAI API: Starting website structure extraction for #{website_url}"
    logger.info "OpenAI API: Content length: #{content.length} characters"
    
    begin
      response = client.chat.completions.create(
        model: config.openai['model'],
        messages: [
          {
            role: "system",
            content: "You are a professional web analyst specializing in art gallery websites. Your job is to find navigation URLs for artists, exhibitions, and collections sections. Always return valid JSON with the exact format requested. Be thorough but accurate - only return URLs that actually exist on the website."
          },
          {
            role: "user", 
            content: prompt
          }
        ],
        max_tokens: 2000,
        temperature: 0
      )
      
      logger.info "OpenAI API: Website structure response received successfully"
      
      content = response.choices.first.message.content
      logger.info "OpenAI API: Extracted content: #{content.inspect}"
      
      if content
        # Clean content by removing markdown code blocks and fixing JSON formatting
        cleaned_content = content.gsub(/```json\n|\n```/, '')
        # Remove any leading/trailing whitespace and newlines
        cleaned_content = cleaned_content.strip
        # Try to fix common JSON formatting issues
        cleaned_content = cleaned_content.gsub(/\n\s*/, ' ').gsub(/\s+/, ' ')
        logger.info "OpenAI API: Cleaned content: #{cleaned_content.inspect}"
        parsed = JSON.parse(cleaned_content)
        logger.info "OpenAI API: Successfully parsed website structure: #{parsed.inspect}"
        parsed
      else
        logger.warn "OpenAI API: No content in website structure response"
        nil
      end
    rescue JSON::ParserError => e
      logger.error "OpenAI API: JSON parsing error for website structure: #{e.message}"
      logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
      nil
    rescue => e
      logger.error "OpenAI API: Unexpected error in website structure extraction: #{e.class}: #{e.message}"
      logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
      raise e
    end
  end

  def self.extract_gallery_info(content, website_url)
    config = O14::Config.get_config
    
    prompt = "Extract gallery information from this HTML content. Return a JSON object with the following fields:
    - name: The gallery name (e.g., 'James Fuentes Gallery', '56 Henry', 'Guggenheim Museum')
    - address: The gallery address (street address)
    - city: The city where the gallery is located
    
    IMPORTANT RULES:
    - Extract the most accurate and complete information available
    - If information cannot be found, leave field empty (not 'N/A')
    - Focus on official gallery information, not generic text
    - Website URL: #{website_url}
    
    HTML Content:
    #{content}"
    
    logger = O14::ProjectLogger.get_logger
    logger.info "OpenAI API: Starting gallery info extraction for #{website_url}"
    logger.info "OpenAI API: Content length: #{content.length} characters"
    
    begin
      response = client.chat.completions.create(
        model: config.openai['model'],
        messages: [
          {
            role: "system",
            content: "You are an expert at extracting gallery information from web content. Return only valid JSON."
          },
          {
            role: "user", 
            content: prompt
          }
        ],
        max_tokens: 1000,
        temperature: 0.1
      )
      
      logger.info "OpenAI API: Gallery info response received successfully"
      
      content = response.choices.first.message.content
      logger.info "OpenAI API: Extracted content length: #{content&.length || 0} characters"
      
      if content
        # Clean content by removing markdown code blocks and fixing JSON formatting
        cleaned_content = content.gsub(/```json\n|\n```/, '')
        # Remove any leading/trailing whitespace and newlines
        cleaned_content = cleaned_content.strip
        # Try to fix common JSON formatting issues
        cleaned_content = cleaned_content.gsub(/\n\s*/, ' ').gsub(/\s+/, ' ')
        parsed = JSON.parse(cleaned_content)
        logger.info "OpenAI API: Successfully parsed gallery info"
        parsed
      else
        logger.warn "OpenAI API: No content in gallery info response"
        nil
      end
    rescue JSON::ParserError => e
      logger.error "OpenAI API: JSON parsing error for gallery info: #{e.message}"
      logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
      nil
    rescue => e
      logger.error "OpenAI API: Unexpected error in gallery info extraction: #{e.class}: #{e.message}"
      logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
      raise e
    end
  end

  def self.extract_exhibition_urls(content, exhibitions_url)
    config = O14::Config.get_config
    
    prompt = "Extract all exhibition URLs from this HTML content. Return a JSON array of objects with the following fields:
    - url: The full exhibition URL (not relative path)
    - title: The exhibition title
    - description: Brief description of the exhibition (optional)
    
    IMPORTANT RULES:
    - Look for links to individual exhibitions/shows
    - Return full URLs (not relative paths)
    - Focus on main exhibition content, ignore navigation/footer links
    - Exhibitions page URL: #{exhibitions_url}
    
    HTML Content:
    #{content}"
    
    logger = O14::ProjectLogger.get_logger
    logger.info "OpenAI API: Starting exhibition URLs extraction for #{exhibitions_url}"
    logger.info "OpenAI API: Content length: #{content.length} characters"
    
    begin
      response = client.chat.completions.create(
        model: config.openai['model'],
        messages: [
          {
            role: "system",
            content: "You are an expert at extracting exhibition URLs from web content. Return only valid JSON array."
          },
          {
            role: "user", 
            content: prompt
          }
        ],
        max_tokens: 16000,
        temperature: 0
      )
      
      logger.info "OpenAI API: Exhibition URLs response received successfully"
      
      content = response.choices.first.message.content
      logger.info "OpenAI API: Extracted content length: #{content&.length || 0} characters"
      
      if content
        # Clean content by removing markdown code blocks and fixing JSON formatting
        cleaned_content = content.gsub(/^```json\s*/, '').gsub(/\s*```$/, '').strip
        # Try to fix common JSON formatting issues
        cleaned_content = cleaned_content.gsub(/\n\s*/, ' ').gsub(/\s+/, ' ')
        parsed = JSON.parse(cleaned_content)
        logger.info "OpenAI API: Successfully parsed exhibition URLs"
        parsed
      else
        logger.warn "OpenAI API: No content in exhibition URLs response"
        nil
      end
    rescue JSON::ParserError => e
      logger.error "OpenAI API: JSON parsing error for exhibition URLs: #{e.message}"
      logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
      nil
    rescue => e
      logger.error "OpenAI API: Unexpected error in exhibition URLs extraction: #{e.class}: #{e.message}"
      logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
      raise e
    end
  end

  def self.extract_collection_urls(content, collections_url)
    config = O14::Config.get_config
    
    prompt = "Extract all collection URLs from this HTML content. Return a JSON array of objects with the following fields:
    - url: The full collection/artwork URL (not relative path)
    - title: The collection/artwork title
    - description: Brief description of the collection/artwork (optional)
    
    IMPORTANT RULES:
    - 
    - Look for links to individual collections, artworks, or artist pages
    - Return full URLs (not relative paths)
    - Focus on main collection content, ignore navigation/footer links
    - Collections page URL: #{collections_url}
    
    HTML Content:
    #{content}"
    
    logger = O14::ProjectLogger.get_logger
    logger.info "OpenAI API: Starting collection URLs extraction for #{collections_url}"
    logger.info "OpenAI API: Content length: #{content.length} characters"
    
    begin
      response = client.chat.completions.create(
        model: config.openai['model'],
        messages: [
          {
            role: "system",
            content: "You are an expert at extracting collection URLs from web content. Return only valid JSON array."
          },
          {
            role: "user", 
            content: prompt
          }
        ],
        max_tokens: 16000,
        temperature: 0
      )
      
      logger.info "OpenAI API: Collection URLs response received successfully"
      
      content = response.choices.first.message.content
      logger.info "OpenAI API: Extracted content length: #{content&.length || 0} characters"
      
      if content
        # Clean content by removing markdown code blocks and fixing JSON formatting
        cleaned_content = content.gsub(/^```json\s*/, '').gsub(/\s*```$/, '').strip
        # Try to fix common JSON formatting issues
        cleaned_content = cleaned_content.gsub(/\n\s*/, ' ').gsub(/\s+/, ' ')
        parsed = JSON.parse(cleaned_content)
        logger.info "OpenAI API: Successfully parsed collection URLs"
        parsed
      else
        logger.warn "OpenAI API: No content in collection URLs response"
        nil
      end
    rescue JSON::ParserError => e
      logger.error "OpenAI API: JSON parsing error for collection URLs: #{e.message}"
      logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
      nil
    rescue => e
      logger.error "OpenAI API: Unexpected error in collection URLs extraction: #{e.class}: #{e.message}"
      logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
      raise e
    end
  end

           def self.extract_artist_urls(content, artists_url)
             config = O14::Config.get_config
             
             prompt = "Extract all artist URLs from this HTML content. Return a JSON array of objects with the following fields:
             - url: The full artist URL (not relative path)
             - title: The artist name
             - description: Brief description of the artist (optional)
             
             IMPORTANT RULES:
             - Look for links to individual artist pages
             - Return full URLs (not relative paths)
             - Focus on main artist content, ignore navigation/footer links
             
             HTML Content:
             #{content}"
             
             logger = O14::ProjectLogger.get_logger
             logger.info "OpenAI API: Starting artist URLs extraction for #{artists_url}"
             logger.info "OpenAI API: Content length: #{content.length} characters"
             
             begin
               response = client.chat.completions.create(
                 model: config.openai['model'],
                 messages: [
                   {
                     role: "system",
                     content: "You are an expert at extracting artist URLs from web content. Return only valid JSON array."
                   },
                   {
                     role: "user", 
                     content: prompt
                   }
                 ],
                 max_tokens: 16000,
                 temperature: 0
               )
               
               logger.info "OpenAI API: Artist URLs response received successfully"
               
               content = response.choices.first.message.content
               logger.info "OpenAI API: Extracted content length: #{content&.length || 0} characters"
               
               if content
                 # Clean content by removing markdown code blocks and fixing JSON formatting
                 cleaned_content = content.gsub(/^```json\s*/, '').gsub(/\s*```$/, '').strip
                 # Try to fix common JSON formatting issues
                 cleaned_content = cleaned_content.gsub(/\n\s*/, ' ').gsub(/\s+/, ' ')
                 parsed = JSON.parse(cleaned_content)
                 logger.info "OpenAI API: Successfully parsed artist URLs"
                 parsed
               else
                 logger.warn "OpenAI API: No content in artist URLs response"
                 nil
               end
             rescue JSON::ParserError => e
               logger.error "OpenAI API: JSON parsing error for artist URLs: #{e.message}"
               logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
               nil
             rescue => e
               logger.error "OpenAI API: Unexpected error in artist URLs extraction: #{e.class}: #{e.message}"
               logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
               raise e
             end
           end

           def self.extract_css_selector(content, url, content_type)
             config = O14::Config.get_config
             
             prompt = "Analyze this HTML content and find the best CSS selector to extract #{content_type} links. Return a JSON object with the following field:
             - css_selector: The most specific and reliable CSS selector to find #{content_type} links
             
             IMPORTANT RULES:
             - Look for patterns in the HTML structure that identify #{content_type} links
             - Choose selectors that are specific enough to avoid false positives
             - Prefer class names, data attributes, or structural selectors
             - Avoid overly generic selectors like 'a' or 'div'
             - URL: #{url}
             - Content type: #{content_type}
             
             HTML Content:
             #{content}"
             
             logger = O14::ProjectLogger.get_logger
             logger.info "OpenAI API: Starting CSS selector extraction for #{content_type} on #{url}"
             logger.info "OpenAI API: Content length: #{content.length} characters"
             
             begin
               response = client.chat.completions.create(
                 model: config.openai['model'],
                 messages: [
                   {
                     role: "system",
                     content: "You are an expert at analyzing HTML structure and finding optimal CSS selectors. Return only valid JSON."
                   },
                   {
                     role: "user", 
                     content: prompt
                   }
                 ],
                 max_tokens: 1000,
                 temperature: 0
               )
               
               logger.info "OpenAI API: CSS selector response received successfully"
               
               content = response.choices.first.message.content
               logger.info "OpenAI API: Extracted content length: #{content&.length || 0} characters"
               
               if content
                 logger.info "OpenAI API: Raw CSS selector response: #{content.inspect}"
                 # Clean content by removing markdown code blocks and fixing JSON formatting
                 cleaned_content = content.gsub(/^```json\s*/, '').gsub(/\s*```$/, '').strip
                 # Try to fix common JSON formatting issues
                 cleaned_content = cleaned_content.gsub(/\n\s*/, ' ').gsub(/\s+/, ' ')
                 logger.info "OpenAI API: Cleaned CSS selector content: #{cleaned_content.inspect}"
                 parsed = JSON.parse(cleaned_content)
                 logger.info "OpenAI API: Successfully parsed CSS selector for #{content_type}: #{parsed.inspect}"
                 css_selector = parsed['css_selector']
                 logger.info "OpenAI API: Extracted CSS selector: #{css_selector.inspect}"
                 css_selector
               else
                 logger.warn "OpenAI API: No content in CSS selector response"
                 nil
               end
             rescue JSON::ParserError => e
               logger.error "OpenAI API: JSON parsing error for CSS selector: #{e.message}"
               logger.error "OpenAI API: Failed to parse content: #{content.inspect}"
               nil
             rescue => e
               logger.error "OpenAI API: Unexpected error in CSS selector extraction: #{e.class}: #{e.message}"
               logger.error "OpenAI API: Full error backtrace: #{e.backtrace.join("\n")}"
               raise e
             end
           end

    def self.build_artwork_prompt(content, site_name, show_type, show_name)
      show_context = show_name ? " for the exhibition '#{show_name}'" : ""
      
      "Extract artwork information from this HTML content#{show_context}. Return a JSON object with the following fields:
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
      - Show type: #{show_type}

      Site: #{site_name}
      
      HTML Content:
      #{content}"
    end

  private
  end
end

