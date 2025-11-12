require 'yaml'
require 'mechanize'
require 'nokogiri'
require 'open-uri'
require 'mysql2'
require 'json'
require 'digest'
require 'fileutils'
require 'net/http'


# Disable SSL warnings
I_KNOW_THAT_OPENSSL_VERIFY_PEER_EQUALS_VERIFY_NONE_IS_WRONG = nil

module Parser
  class ArtGalleryParser
    def self.run
      logger.info 'Art Gallery Parser started'
      logger.info "Database connection: #{db.test_connection ? 'OK' : 'FAILED'}"
      logger.info "Configuration loaded: #{O14::Config.get_config ? 'OK' : 'FAILED'}"
      
      # Initialize categories from requirements
      logger.info 'Initializing categories from requirements'
      initialize_categories
      process_categories
      process_artists_urls
      process_products
      export_to_json

      
      
      logger.info 'Art Gallery Parser completed'
    rescue StandardError => e
      logger.error "Parser error: #{e.message}"
      logger.error e.backtrace.join("\n")
    rescue Interrupt
      logger.info('The script was interrupted')
    end

    private

    def self.export_to_json
      products_data = db[:products].where(is_processed: true).map do |product|
        artist = db[:artists].where(id: product[:artist_id]).first
        {
          "image_id" => SecureRandom.uuid,
          "artist" => artist[:title],
          "title" => product[:title],
          "material" => product[:material],
          "width" => product[:width].to_f,
          "height" => product[:height].to_f,
          "year" => product[:year],
          "image_url" => product[:image_url],
          "source_url" => product[:source_url]
        }
      end
  
      json_data = JSON.pretty_generate(products_data)
      File.open('products.json', 'w') do |file|
        file.write(json_data)
      end
    
      puts "Data successfully exported to products.json"
    end

    def self.process_products
      db[:products].where(is_processed: false).each do |product|
        begin
        logger.info "Processing product page: #{product[:source_url]}}"
        html = fetch_page_content(product[:source_url], false)
        doc = Nokogiri::HTML(html)
        inner_html = doc.at_css('h1.text-centered, h1.m_small_type')&.inner_html
        artist_link = doc.at_css('a[href^="/artists/"]')
        artist = artist_link ? artist_link['href'].split('/')[2] : nil
        title = doc.at_css('h1.text-centered em, h1.m_small_type em')&.text&.strip
        material = inner_html&.match(/<br>\s*(.*?)\s*<br>/)&.captures&.first&.strip
        year = doc.at_css('time').text.strip rescue ''
        dimensions = doc.at_css('h1.text-centered span, h1.m_small_type span')&.text&.strip
        width = ''
        height = ''
        if dimensions
          if dimensions.include?('in')
            _, centimeters = dimensions.split('in').map(&:strip)
          else
            _, centimeters = dimensions.split(' / ').map(&:strip)
          end
          if centimeters
            centimeters = centimeters.gsub('cm', '').strip
            centimeters = centimeters.gsub('/', '').strip
            centimeters_values = centimeters.split(' × ').map(&:strip)
            width = centimeters_values[0]
            height = centimeters_values[1]
          end
        end
        
        image_url = doc.at_css('img')['src'] if doc.at_css('img')

        db[:products].where(id: product[:id]).update(artist: artist, title: title, material: material, year: year, width: width, height: height, image_url: image_url, is_processed: true)
        rescue StandardError => e
          logger.error "Error processing product #{product[:id]}: #{e.message}"
        end
      end
    end

    def self.process_artists_urls
      db[:artists].each do |artist|
        logger.info "Processing artist page: #{artist[:url]}}"
        website = db[:websites].where(id: artist[:website_id]).first
        css_selector = website[:artists_css_selector]
        if css_selector.nil?
        
          css_selector =  find_artists_css_selector(artist[:url])
          db[:websites].where(id: artist[:website_id]).update(artists_css_selector: css_selector)
          logger.info "Updated artists CSS selector for #{artist[:website_id]}: #{css_selector}"
          
        end
        if website[:is_parse_by_artist_page] == false
          products_urls = process_artist_url(artist[:url], css_selector, website[:is_parse_with_browser])


          # Save products_urls to database
          if products_urls && products_urls.any?
            logger.info "Saving #{products_urls.length} product URLs to database"
            products_urls.each do |product_url|
              hashed_source_url = get_md5_hash(product_url)
              # Check if product already exists
              existing_product = db[:products].where(
                hashed_source_url: hashed_source_url
              ).first
              
              unless existing_product
                db[:products].insert(
                  website_id: artist[:website_id],
                  artist_id: artist[:id],
                  source_url: product_url,
                  is_processed: 0,
                  hashed_source_url: hashed_source_url
                )
                logger.info "Saved product URL: #{product_url}"
              end
            end
          else
            logger.info "No product URLs found for artist: #{artist[:url]}"
          end
        end
      end
    end


    def self.process_artist_url(url, css_selector, is_with_browser = false)
      logger.info "🔍 Processing artist URL: #{url}"
      logger.info "  CSS Selector: #{css_selector}"
      
      html = fetch_page_content(url, is_with_browser)
      doc = Nokogiri::HTML(html)

      links = doc.css(css_selector)
      logger.info "  Found #{links.length} elements matching selector"

      hrefs = links.map { |a| a['href'] }.compact
      logger.info "  Found #{hrefs.length} links with href attributes"
      

      absolute_hrefs = hrefs.map! do |href|
        begin
          # Only encode spaces and special characters, not the path structure
          encoded_href = href.gsub(' ', '%20').gsub(',', '%2C').gsub('(', '%28').gsub(')', '%29')
          absolute_url = URI.join(url, encoded_href).to_s
          absolute_url
        rescue URI::InvalidURIError => e
          logger.warn "  ⚠️ Invalid URI, skipping: #{href} - #{e.message}"
          nil
        end
      end.compact

      logger.info "  ✅ Final result: #{absolute_hrefs.length} absolute URLs"
      absolute_hrefs.each_with_index do |final_url, index|
        logger.info "    #{index + 1}. #{final_url}"
      end

      absolute_hrefs
    end


    def self.get_md5_hash(text)
      Digest::MD5.hexdigest(text)
    end 

    def self.process_category_url(url, artist_id, website_id)
      begin
        content = fetch_page_content(url)
        return unless content
        products_urls = O14::OpenAIClient.extract_products_urls(content, url)
        
        if products_urls && products_urls.any?
          logger.info "Found #{products_urls.length} exhibition URLs"
          products_urls.each do |product_url|
            next unless product_url['url']
            existing_url = db[:products].where(artist_id: artist_id, url: product_url['url']).first
            unless existing_url
              db[:products].insert(
                website_id: website_id,
                artist_id: artist_id,
                source_url: product_url['url'],
                show_name: product_url['title'],
                is_processed: 0
              )
              logger.info "Saved product URL: #{product_url['url']}"
            end 
          end
        else
          logger.warn "No product URLs found for #{url}"
        end
        
      rescue => e
        logger.error "Error processing product URL for #{url}: #{e.message}"
      end
    end

    def self.initialize_categories
      # Clear subpages and products to prevent duplicates, but preserve main website structure
      website_urls = [
        'https://www.guggenheim.org',
        'https://www.jamesfuentes.com',
        'https://www.56henry.nyc'
      ]

      website_urls.each do |website_url|
        logger.info "Processing website: #{website_url}"
        
        # Extract domain from URL
        domain = URI.parse(website_url).host
        
        # Check if website already exists in database
        existing_website = db[:websites].where(domain: domain).first

        is_completely_processed = existing_website &&
        (existing_website[:artists_url] != nil  || 
        existing_website[:exhibitions_url] != nil
        existing_website[:collections_url] != nil)
        
        unless is_completely_processed
          logger.info "🔄 Website #{domain}, running GPT extraction"
          logger.info "  - Artists URL: #{existing_website&.dig(:artists_url) || 'NOT SET'}"
          logger.info "  - Exhibitions URL: #{existing_website&.dig(:exhibitions_url) || 'NOT SET'}"
          logger.info "  - Collections URL: #{existing_website&.dig(:collections_url) || 'NOT SET'}"
          
          
          begin
            website_structure = O14::OpenAIClient.extract_website_structure(website_url, domain)
            logger.info "GPT extracted  #{domain}"
            
            # Save website structure to database
            website_id = save_website_structure(domain, website_structure, website_url)
            
            # Get or create gallery
            gallery_id = get_or_create_gallery(website_id, domain)
            
          rescue => e
            logger.error "Failed to extract structure : #{domain}: #{e.message}"
            next
          end
        end
      end
    end
  
  def self.process_categories
    db[:websites].each do |website|
      logger.info "Processing website: #{website[:domain]}"
      
      # Process exhibitions URL if it exists
      if website[:exhibitions_url] && !website[:exhibitions_url].empty?
        logger.info "Processing exhibitions for #{website[:domain]}: #{website[:exhibitions_url]}"
        process_exhibitions_url(website[:exhibitions_url], website[:id])
      else
        logger.info "No exhibitions URL for #{website[:domain]}"
      end
      
      # Process collections URL if it exists
      if website[:collections_url] && !website[:collections_url].empty?
        logger.info "Processing collections for #{website[:domain]}: #{website[:collections_url]}"
        process_collections_url(website[:collections_url], website[:id])
      else
        logger.info "No collections URL for #{website[:domain]}"
      end
      
      # Process artists URL if it exists
      if website[:artists_url] && !website[:artists_url].empty?
        logger.info "Processing artists for #{website[:domain]}: #{website[:artists_url]}"
        process_artists_url(website[:artists_url], website[:id], website[:is_parse_with_browser])
      else
        logger.info "No artists URL for #{website[:domain]}"
      end
    end
  end


  def self.get_next_website
    db[:websites].where(is_active: 1).first
  end

  def self.process_exhibitions_url(url, website_id)
    begin
      # Fetch exhibitions page content
      content = fetch_page_content(url)
      return unless content
      
      # Extract exhibition URLs using GPT
      exhibition_urls = O14::OpenAIClient.extract_exhibition_urls(content, url)
      
      if exhibition_urls && exhibition_urls.any?
        logger.info "Found #{exhibition_urls.length} exhibition URLs"
        
        # Save found URLs to database
        exhibition_urls.each do |url_data|
          next unless url_data['url']
          
          
          hashed_url = get_md5_hash(url_data['url'])
          existing_url = db[:exhibitions].where(hashed_url: hashed_url).first
          unless existing_url
            db[:exhibitions].insert(
              website_id: website_id,
              url: url_data['url'],
              title: url_data['title'] || '',
              description: url_data['description'] || '',
              hashed_url: hashed_url,
              is_processed: 0,
            )
          end
          
          logger.info "Saved exhibition URL: #{url_data['url']}"
        end
      else
        logger.warn "No exhibition URLs found for #{url}"
      end
      
    rescue => e
      logger.error "Error processing exhibitions URL for #{url}: #{e.message}"
    end
  end

  def self.process_collections_url(url, website_id)
    begin
    
      content = fetch_page_content(url)
      return unless content
  
      collection_urls = O14::OpenAIClient.extract_collection_urls(content, url)
      
      if collection_urls && collection_urls.any?
        logger.info "Found #{collection_urls.length} collection URLs"
  
        collection_urls.each do |url_data|
          next unless url_data['url']
          
          hashed_url = get_md5_hash(url_data['url'])
          existing_url = db[:collections].where(hashed_url: hashed_url).first
          unless existing_url
            db[:collections].insert(
              website_id: website_id,
              url: url_data['url'],
              title: url_data['title'] || '',
              description: url_data['description'] || '',
              hashed_url: hashed_url,
              is_processed: 0
            )
          end
          
          logger.info "Saved collection URL: #{url_data['url']}"
        end
      else
        logger.warn "No collection URLs found for #{url}"
      end
      
    rescue => e
      logger.error "Error processing collections URL for #{url}: #{e.message}"
    end
  end
      
  def self.process_artists_url(url, website_id, is_with_browser = false)
    begin
      content = fetch_page_content(url, is_with_browser)
      return unless content
      if !is_with_browser
        # Extract artist URLs using GPT
        artist_urls = O14::OpenAIClient.extract_artist_urls(content, url)
        
        if artist_urls && artist_urls.any?
          logger.info "Found #{artist_urls.length} artist URLs"
          
          # Save found URLs to database
          artist_urls.each do |url_data|
            next unless url_data['url']
            
            # Convert relative URLs to absolute
            
            # Check if URL already exists to avoid duplicates
            hashed_url = get_md5_hash(url_data['url'])
            existing_url = db[:artists].where(hashed_url: hashed_url).first
            unless existing_url
              db[:artists].insert(
                website_id: website_id,
                url: url_data['url'],
                title: url_data['title'] || '',
                description: url_data['description'] || '',
                is_processed: 0,
                hashed_url: hashed_url
              )
            end
            
            logger.info "Saved artist URL: #{url_data['url']}"
          end
        else
          logger.warn "No artist URLs found for #{url}"
        end
      else
        doc = Nokogiri::HTML(content)
        artist_urls = doc.css('.space-12-16-above>a')
        artist_urls.each do |artist_url|
          hashed_url = get_md5_hash(artist_url['href'])
          existing_url = db[:artists].where(hashed_url: hashed_url).first
          unless existing_url
            db[:artists].insert(website_id: website_id, url: "https://www.guggenheim.org" + artist_url['href'], title: artist_url.text,  is_processed: 0, hashed_url: hashed_url)
          end
        end
      end
      
    rescue => e
        logger.error "Error processing artists URL for #{url}: #{e.message}"
    end
  end

  def self.fetch_page_content(url, is_with_browser = false)
    
    begin
      if is_with_browser
        browser = O14::PuppeteerBrowser.get_driver
        page = browser.new_page
        page.goto(url)
        sleep(10)
        content = page.content
       
      else
        agent = Mechanize.new
        agent.verify_mode = OpenSSL::SSL::VERIFY_NONE
        agent.read_timeout = 30
        agent.open_timeout = 10
        agent.user_agent = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36'
        
        page = agent.get(url)
        content = page.body
        logger.info "🔍 MECHANIZE: Successfully fetched page. Content length: #{content.length} characters"
        logger.info "🔍 MECHANIZE: First 500 characters: #{content[0..500]}"
      end
        # If content is too short, it might be a JS page - try Playwright
      #  if content.length < 1000
      #    logger.info "Content seems minimal, trying Playwright for JS content..."
      #    js_content = O14::PlaywrightClient.get_page_content(url)
      #    if js_content && js_content.length > content.length
      #      content = js_content
      #      logger.info "Playwright found more content: #{content.length} characters"
      #    end
      #  end
      
      logger.info "🔍 FINAL: Returning content with length: #{content.length} characters"
      logger.info "🔍 FINAL: First 200 characters: #{content[0..200]}"
      content
      
    rescue Net::HTTPInternalServerError => e
      logger.error "Server error (500) for URL #{url}: #{e.message}"
      nil
    rescue Net::HTTPNotFound => e
      logger.error "Page not found (404) for URL #{url}: #{e.message}"
      nil
    rescue Mechanize::ResponseCodeError => e
      logger.error "Error fetching URL #{url}: #{e.class}: #{e.message}"
      nil
    rescue Timeout::Error => e
      logger.error "Timeout fetching URL #{url}: #{e.class}: #{e.message}"
      nil
    rescue Net::HTTPError => e
      logger.error "HTTP error fetching URL #{url}: #{e.class}: #{e.message}"
      nil
    rescue StandardError => e
      logger.error "Error fetching URL #{url}: #{e.class}: #{e.message}"
      nil
    end
  end

           def self.find_artists_css_selector(url)
             begin
               logger.info "  📥 Fetching content from: #{url}"
               content = fetch_page_content(url)
               return unless content
               
               logger.info "  🤖 Calling GPT to extract CSS selector..."
               css_selector = O14::OpenAIClient.extract_css_selector(content, url, 'artists')
               puts "URLURLURLURLURLURLURLURU: #{url}"
               logger.info "  📤 GPT returned CSS selector: #{css_selector.inspect}"
               return css_selector
             rescue => e
               logger.error "  ❌ Error extracting artists CSS selector for #{url}: #{e.message}"
               logger.error "  📍 Backtrace: #{e.backtrace.first(3).join(', ')}"
             end
           end
      
           def self.find_collections_css_selector(website)
             logger.info "🔍 Checking collections CSS selector for #{website[:domain]}"
             logger.info "  Current selector: #{website[:collections_css_selector] || 'NOT SET'}"
             
             if website[:collections_css_selector] && !website[:collections_css_selector].empty?
               logger.info "  ✅ Collections CSS selector already exists, skipping"
               return
             end
             
             begin
               logger.info "  📥 Fetching content from: #{website[:collections_url]}"
               content = fetch_page_content(website[:collections_url])
               return unless content
               
               logger.info "  🤖 Calling GPT to extract CSS selector..."
               css_selector = O14::OpenAIClient.extract_css_selector(content, website[:domain], 'collections')
               logger.info "  📤 GPT returned CSS selector: #{css_selector.inspect}"
               
               if css_selector && !css_selector.empty?
                 logger.info "  💾 Saving CSS selector to database..."
                 result = db[:websites].where(id: website[:id]).update(collections_css_selector: css_selector)
                 logger.info "  ✅ Updated collections CSS selector for #{website[:domain]}: #{css_selector}"
                 logger.info "  📊 Database update result: #{result.inspect}"
               else
                 logger.warn "  ⚠️ No CSS selector returned from GPT for #{website[:domain]}"
               end
               
             rescue => e
               logger.error "  ❌ Error extracting collections CSS selector for #{website[:domain]}: #{e.message}"
               logger.error "  📍 Backtrace: #{e.backtrace.first(3).join(', ')}"
             end
           end

           def self.find_exhibitions_css_selector(website)
             logger.info "🔍 Checking exhibitions CSS selector for #{website[:domain]}"
             logger.info "  Current selector: #{website[:exhibitions_css_selector] || 'NOT SET'}"
             
             if website[:exhibitions_css_selector] && !website[:exhibitions_css_selector].empty?
               logger.info "  ✅ Exhibitions CSS selector already exists, skipping"
               return
             end
             
             begin
               logger.info "  📥 Fetching content from: #{website[:exhibitions_url]}"
               content = fetch_page_content(website[:exhibitions_url])
               return unless content
               
               logger.info "  🤖 Calling GPT to extract CSS selector..."
               css_selector = O14::OpenAIClient.extract_css_selector(content, website[:domain], 'exhibitions')
               logger.info "  📤 GPT returned CSS selector: #{css_selector.inspect}"
               
               if css_selector && !css_selector.empty?
                 logger.info "  💾 Saving CSS selector to database..."
                 result = db[:websites].where(id: website[:id]).update(exhibitions_css_selector: css_selector)
                 logger.info "  ✅ Updated exhibitions CSS selector for #{website[:domain]}: #{css_selector}"
                 logger.info "  📊 Database update result: #{result.inspect}"
               else
                 logger.warn "  ⚠️ No CSS selector returned from GPT for #{website[:domain]}"
               end
               
             rescue => e
               logger.error "  ❌ Error extracting exhibitions CSS selector for #{website[:domain]}: #{e.message}"
               logger.error "  📍 Backtrace: #{e.backtrace.first(3).join(', ')}"
             end
           end

           def self.process_all_categories_with_css_selectors(website)
             begin
               # Get all found URLs for this website
               categories = db[:categories].where(website_id: website[:id], is_processed: 0)
               
               logger.info "Found #{categories.count} unprocessed URLs for #{website[:domain]}"
               
               # Get fresh website data with CSS selectors
               fresh_website = db[:websites].where(id: website[:id]).first
               
               if fresh_website.nil?
                 logger.error "Could not find website with ID: #{website[:id]}"
                 return
               end
               
               categories.each do |found_url|
                 logger.info "Processing URL: #{found_url[:url]} (type: #{found_url[:url_type]})"
                 
                 # Get the appropriate CSS selector based on URL type
                 css_selector = case found_url[:url_type]
                 when 'artist'
                   fresh_website['artists_css_selector']
                 when 'collection'
                   fresh_website['collections_css_selector']
                 when 'exhibition'
                   fresh_website['exhibitions_css_selector']
                 else
                   nil
                 end
                 
                 logger.info "  🎯 CSS selector for #{found_url[:url_type]}: #{css_selector || 'NOT SET'}"
                 
                 if css_selector && !css_selector.empty?
                   logger.info "  ✅ Using CSS selector: #{css_selector}"
                   # Fetch page content
                   content = fetch_page_content(found_url[:url])
                   if content
                     # Extract images using CSS selector
                     images = extract_images_with_css_selector(content, found_url[:url], css_selector, found_url[:url_type])
                     
                     if images && images.any?
                       logger.info "Found #{images.length} images on #{found_url[:url]}"
                       
                       # Process each image
                       images.each do |image_data|
                         process_image_data(website, found_url, image_data)
                       end
                     else
                       logger.warn "No images found on #{found_url[:url]} using CSS selector: #{css_selector}"
                     end
                   else
                     logger.error "Failed to fetch content for #{found_url[:url]}"
                   end
                 else
                   logger.warn "  ❌ No CSS selector available for URL type: #{found_url[:url_type]}"
                 end
                 
                 # Mark URL as processed
                 db[:categories].where(id: found_url[:id]).update(is_processed: 1)
               end
               
             rescue => e
               logger.error "Error processing found URLs with CSS selectors for #{website[:domain]}: #{e.message}"
             end
           end

           def self.extract_images_with_css_selector(content, url, css_selector, content_type) #Extract_products_urls_with_css_selector
             begin
               require 'nokogiri'
               
               doc = Nokogiri::HTML(content)
               images = []
               
               # Find elements using CSS selector
               elements = doc.css(css_selector)
               logger.info "Found #{elements.length} elements using CSS selector: #{css_selector}"
               
               elements.each do |element|
                 # Look for images within the element
                 img_tags = element.css('img')
                 
                 img_tags.each do |img|
                   src = img['src']
                   next unless src
                   
                   # Convert relative URLs to absolute
                   if src.start_with?('/')
                     base_url = "https://#{URI.parse(url).host}"
                     src = "#{base_url}#{src}"
                   elsif src.start_with?('//')
                     src = "https:#{src}"
                   elsif !src.start_with?('http')
                     base_url = url.gsub(/\/[^\/]*$/, '/')
                     src = "#{base_url}#{src}"
                   end
                   
                   # Extract alt text and title
                   alt_text = img['alt'] || img['title'] || ''
                   
                   # Try to get artwork title from parent elements
                   title = extract_title_from_element(element)
                   
                   # Try to get artist name from parent elements
                   artist = extract_artist_from_element(element)
                   
                   images << {
                     'url' => src,
                     'alt_text' => alt_text,
                     'title' => title,
                     'artist' => artist
                   }
                 end
                 
                 # Also check for background images
                 style = element['style']
                 if style && style.include?('background-image')
                   bg_match = style.match(/background-image:\s*url\(['"]?([^'"]+)['"]?\)/)
                   if bg_match
                     bg_src = bg_match[1]
                     
                     # Convert relative URLs to absolute
                     if bg_src.start_with?('/')
                       base_url = "https://#{URI.parse(url).host}"
                       bg_src = "#{base_url}#{bg_src}"
                     elsif bg_src.start_with?('//')
                       bg_src = "https:#{bg_src}"
                     elsif !bg_src.start_with?('http')
                       base_url = url.gsub(/\/[^\/]*$/, '/')
                       bg_src = "#{base_url}#{bg_src}"
                     end
                     
                     title = extract_title_from_element(element)
                     artist = extract_artist_from_element(element)
                     
                     images << {
                       'url' => bg_src,
                       'alt_text' => element.text.strip[0..100] || '',
                       'title' => title,
                       'artist' => artist
                     }
                   end
                 end
               end
               
               logger.info "Extracted #{images.length} images using CSS selector"
               images
               
             rescue => e
               logger.error "Error extracting images with CSS selector: #{e.message}"
               []
        end
      end
      
           def self.extract_title_from_element(element)
             # Try to find title in various ways
             title = element.css('h1, h2, h3, .title, .name').first&.text&.strip
             return title if title && !title.empty?
             
             # Try data attributes
             title = element['data-title'] || element['data-name']
             return title if title && !title.empty?
             
             # Try alt text of images
             img = element.css('img').first
             if img
               alt = img['alt'] || img['title']
               return alt if alt && !alt.empty?
             end
             
             # Try link text
             link = element.css('a').first
             if link
               link_text = link.text.strip
               return link_text if link_text && !link_text.empty?
             end
             
             nil
    end

           def self.extract_artist_from_element(element)
             # Try to find artist in various ways
             artist = element.css('.artist, .author, [class*="artist"], [class*="author"]').first&.text&.strip
             return artist if artist && !artist.empty?
             
             # Try data attributes
             artist = element['data-artist'] || element['data-author']
             return artist if artist && !artist.empty?
             
             # Try to extract from text content
             text = element.text.strip
             if text.include?('by ') || text.include?('By ')
               match = text.match(/(?:by|By)\s+([^,\n]+)/)
               return match[1].strip if match
             end
             
             nil
           end

           def self.process_image_data(website, found_url, image_data)
             begin
               # Download and process the image
               image_result = O14::ImageUtils.download_and_process_image(
                 image_data['url'],
                 website[:domain]
               )
               
               if image_result
                 # Create artwork record
                 artwork_data = {
                   website_id: website[:id],
                   gallery_id: nil, # Will be set later if needed
                   exhibition_id: nil, # Will be set later if needed
                   image_id: image_result[:image_id],
                   show_name: found_url[:title] || found_url[:url_type],
                   artist: image_data['artist'] || 'Unknown Artist',
                   title: image_data['title'] || image_data['alt_text'] || 'Untitled',
                   material: '',
                   width: 0.0,
                   height: 0.0,
                   year: 0,
                   image_url: image_data['url'],
                   image_hash: image_result[:image_hash],
                   source_url: found_url[:url],
                   artist_confidence: 0.5,
                   work_confidence: 0.5,
                   raw_content: '',
                   llm_response: nil,
                   parsing_errors: nil
                 }
                 
                 # Insert artwork record
                 db[:products].insert(artwork_data)
                 logger.info "Inserted artwork: #{artwork_data[:title]} by #{artwork_data[:artist]}"
                 
               else
                 logger.warn "Failed to download/process image: #{image_data['url']}"
               end
               
             rescue => e
               logger.error "Error processing image data: #{e.message}"
             end
           end

  def self.process_exhibition(website, exhibition)
    begin
      logger.info "Starting to process exhibition: #{exhibition[:name]}"
      logger.info "Website: #{website[:domain]}"
      logger.info "Exhibition URL: #{exhibition[:url]}"
      
        agent = Mechanize.new
        agent.verify_mode = OpenSSL::SSL::VERIFY_NONE
      agent.read_timeout = 30
      agent.open_timeout = 10
      agent.user_agent = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36'
      
      logger.info "Mechanize agent configured with SSL verification disabled"
      logger.info "Attempting to fetch URL: #{exhibition[:url]}"
      
      begin
        # Try Mechanize first for static pages
        page = agent.get(exhibition[:url])
        content = page.body
        logger.info "Successfully fetched page with Mechanize. Content length: #{content.length} characters"
        
        # If content is too short, it might be a JS page - try Playwright
        if content.length < 1000
          logger.info "Content seems minimal, trying Playwright for JS content..."
          js_content = O14::PlaywrightClient.get_page_content(exhibition[:url])
          if js_content && js_content.length > content.length
            content = js_content
            logger.info "Playwright found more content: #{content.length} characters"
          end
        end
      rescue Net::HTTPInternalServerError => e
        logger.error "Server error (500) for URL #{exhibition[:url]}: #{e.message}"
        logger.error "This exhibition page is not available on the server"
        return
      rescue Net::HTTPNotFound => e
        logger.error "Page not found (404) for URL #{exhibition[:url]}: #{e.message}"
        logger.error "This exhibition page does not exist"
        return
      rescue => e
        logger.error "Error fetching URL #{exhibition[:url]}: #{e.class}: #{e.message}"
        return
      end

        
        # Extract artwork images using LLM
        logger.info "Calling OpenAI API to extract artwork images..."
        begin
          images = O14::OpenAIClient.extract_artwork_images(content, website[:domain])
          logger.info "OpenAI API response for images: #{images.inspect}"
        rescue => e
          logger.error "OpenAI API error when extracting images: #{e.class}: #{e.message}"
          logger.error "Full error backtrace: #{e.backtrace.join("\n")}"
          images = nil
        end
        
               if images && images.any?
                 logger.info "Successfully found #{images.length} images to process"
                 
                 # Extract metadata once for all images in this exhibition
                 logger.info "Calling OpenAI API to extract metadata for exhibition..."
                 begin
                   exhibition_metadata = O14::OpenAIClient.extract_artwork_metadata(
                     content, 
                     website[:domain], 
                     exhibition[:show_type],
                     exhibition[:show_type] == 'exhibition' ? exhibition[:name] : nil
                   )
                   logger.info "OpenAI API response for metadata: #{exhibition_metadata.inspect}"
                 rescue => e
                   logger.error "OpenAI API error when extracting metadata: #{e.class}: #{e.message}"
                   logger.error "Full error backtrace: #{e.backtrace.join("\n")}"
                   exhibition_metadata = nil
                 end
                 
                 # Process each image with corresponding metadata
                 images.each_with_index do |image_data, index|
                   logger.info "Processing image #{index + 1}/#{images.length}: #{image_data.inspect}"
          next unless image_data['url']
          
                   # Fix relative URLs first
                   image_url = image_data['url']
                   if image_url.start_with?('/')
                     # For relative URLs, prepend the website's base URL
                     base_url = "https://#{website[:domain]}"
                     image_url = "#{base_url}#{image_url}"
                   end
          
          # Create output directory
                   output_dir = File.join('scraped_files', website[:domain].gsub('.', '_'))
          O14::ImageUtils.ensure_directory_exists(output_dir)
          
                   # Try to download image to temporary location to get hash
                   temp_path = File.join(output_dir, "temp_#{index}.jpg")
                   downloaded = O14::ImageUtils.download_image(image_url, temp_path)
                   
                   unless downloaded
                     logger.warn "Failed to download image: #{image_url}"
                     next
                   end
          
          # Calculate image hash
                   image_hash = O14::ImageUtils.get_image_hash(temp_path)
          
                   # Check for duplicates in database
          existing_hash = db[:products].where(image_hash: image_hash).first
          if existing_hash
                     logger.info "Duplicate image found in database, skipping: #{image_hash}"
                     File.delete(temp_path) if File.exist?(temp_path)
            next
          end
          
                   # Use hash as filename to prevent duplicates
                   image_path = File.join(output_dir, "#{image_hash}.jpg")
                   
                   # Check if image file already exists
                   if File.exist?(image_path)
                     logger.info "Image file already exists, skipping download: #{image_path}"
                     File.delete(temp_path) if File.exist?(temp_path)
                   else
                     # Move temp file to final location
                     File.rename(temp_path, image_path)
                     logger.info "Downloaded and saved image: #{image_path}"
                   end
                   
                   # Generate UUID for database record
                   image_id = O14::ImageUtils.generate_uuid
                   
                   # Get metadata for this specific image
                   metadata = get_metadata_for_image(exhibition_metadata, index, image_data)
          
          if metadata
            logger.info "Valid metadata found, saving artwork to database"
            
            # Handle different response structures
            if metadata.is_a?(Array)
              # If metadata is an array, take the first item
              artwork_metadata = metadata.first
            elsif metadata.is_a?(Hash) && metadata['exhibition']
              # If metadata has exhibition structure, extract the first work
              exhibition_data = metadata['exhibition']
              if exhibition_data['works'] && exhibition_data['works'].is_a?(Array) && !exhibition_data['works'].empty?
                work = exhibition_data['works'].first
                artwork_metadata = {
                  'artist' => exhibition_data['artist'],
                  'title' => work['title'],
                  'material' => work['material'],
                  'width' => work['width'],
                  'height' => work['height'],
                  'year' => work['year'],
                  'artist_confidence' => work['artist_confidence'].to_f,
                  'work_confidence' => work['work_confidence'].to_f
                }
              else
                # Fallback to exhibition level data
                artwork_metadata = {
                  'artist' => exhibition_data['artist'],
                  'title' => exhibition_data['title'] || '',
                  'material' => exhibition_data['material'] || '',
                  'width' => exhibition_data['width'] || 0.0,
                  'height' => exhibition_data['height'] || 0.0,
                  'year' => exhibition_data['year'] || 0,
                  'artist_confidence' => (exhibition_data['artist_confidence'] || 1.0).to_f,
                  'work_confidence' => (exhibition_data['work_confidence'] || 1.0).to_f
                }
              end
            else
              # If metadata is a simple hash, use it directly
              artwork_metadata = metadata
            end
            
            # Save artwork to database
            artwork_data = {
               website_id: website[:id],
               gallery_id: nil, # Will be set later if needed
              exhibition_id: exhibition[:id],
              image_id: image_id,
              show_name: exhibition[:show_type] == 'inventory' ? 'inventory' : exhibition[:name],
               artist: artwork_metadata['artist'],
               title: artwork_metadata['title'],
               material: artwork_metadata['material'],
               width: artwork_metadata['width'],
               height: artwork_metadata['height'],
               year: artwork_metadata['year'],
               image_url: image_url,
              image_hash: image_hash,
              source_url: exhibition[:url],
               artist_confidence: artwork_metadata['artist_confidence'].to_f,
               work_confidence: artwork_metadata['work_confidence'].to_f,
               raw_content: content[0..10000], # Store first 10k chars
              llm_response: metadata.to_json
            }
            
            begin
            db[:products].insert(artwork_data)
              logger.info "Successfully saved artwork: #{artwork_metadata['title']} by #{artwork_metadata['artist']}"
            rescue => e
              logger.error "Database error when saving artwork: #{e.class}: #{e.message}"
              logger.error "Artwork data: #{artwork_data.inspect}"
            end
          else
            logger.warn "No valid metadata found for image #{index + 1}. Metadata: #{metadata.inspect}"
            File.delete(image_path) if File.exist?(image_path)
          end
        end
        else
          logger.warn "No images found or images extraction failed. Images: #{images.inspect}"
        end
        
      rescue => e
      logger.error "Error processing exhibition #{exhibition[:name]}: #{e.message}"
      logger.error e.backtrace.join("\n")
    end
  end

  def self.process_exhibition_with_duplicate_check(website, exhibition)
    begin
      logger.info "Starting to process collection with duplicate check: #{exhibition[:name]}"
      logger.info "Website: #{website[:domain]}"
      logger.info "Exhibition URL: #{exhibition[:url]}"
      
      agent = Mechanize.new
      agent.verify_mode = OpenSSL::SSL::VERIFY_NONE
      agent.read_timeout = 30
      agent.open_timeout = 10
      agent.user_agent = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36'
      
      begin
        page = agent.get(exhibition[:url])
        content = page.body
        logger.info "Successfully fetched page. Content length: #{content.length} characters"
      rescue Net::HTTPInternalServerError => e
        logger.error "Server error (500) for URL #{exhibition[:url]}: #{e.message}"
        return
      rescue Net::HTTPNotFound => e
        logger.error "Page not found (404) for URL #{exhibition[:url]}: #{e.message}"
        return
      rescue Mechanize::ResponseCodeError => e
        logger.error "Error fetching URL #{exhibition[:url]}: #{e.class}: #{e.message}"
        return
      rescue Net::TimeoutError => e
        logger.error "Timeout fetching URL #{exhibition[:url]}: #{e.class}: #{e.message}"
        return
      rescue Net::HTTPError => e
        logger.error "HTTP error fetching URL #{exhibition[:url]}: #{e.class}: #{e.message}"
        return
      rescue StandardError => e
        logger.error "Error fetching URL #{exhibition[:url]}: #{e.class}: #{e.message}"
        return
      end

      # Extract artwork images using LLM
      logger.info "Calling OpenAI API to extract artwork images..."
      begin
        images = O14::OpenAIClient.extract_artwork_images(content, website[:domain])
        logger.info "OpenAI API response for images: #{images.inspect}"
      rescue => e
        logger.error "OpenAI API error when extracting images: #{e.class}: #{e.message}"
        logger.error "Full error backtrace: #{e.backtrace.join("\n")}"
        images = nil
      end
      
      if images && images.any?
        logger.info "Successfully found #{images.length} images to process"
                 
        # Process each image (with duplicate check)
        images.each_with_index do |image_data, index|
          logger.info "Processing image #{index + 1}/#{images.length}: #{image_data.inspect}"
          next unless image_data['url']
        
          # Fix relative URLs first
          image_url = image_data['url']
          if image_url.start_with?('/')
            # For relative URLs, prepend the website's base URL
            base_url = "https://#{website[:domain]}"
            image_url = "#{base_url}#{image_url}"
          end
          
          # Create output directory
          output_dir = File.join('scraped_files', website[:domain].gsub('.', '_'))
          O14::ImageUtils.ensure_directory_exists(output_dir)
          
          # Try to download image to temporary location to get hash
          temp_path = File.join(output_dir, "temp_#{index}.jpg")
          downloaded = O14::ImageUtils.download_image(image_url, temp_path)
          
          unless downloaded
            logger.warn "Failed to download image: #{image_url}"
            next
          end
          
          # Calculate image hash
          image_hash = O14::ImageUtils.get_image_hash(temp_path)
          
          # Check for duplicates in database (more strict for collections)
          existing_hash = db[:products].where(image_hash: image_hash).first
          if existing_hash
            logger.info "Duplicate image found in database, skipping: #{image_hash}"
            File.delete(temp_path) if File.exist?(temp_path)
            next
          end
          
          # Use hash as filename to prevent duplicates
          image_path = File.join(output_dir, "#{image_hash}.jpg")
          
          # Check if image file already exists
          if File.exist?(image_path)
            logger.info "Image file already exists, skipping download: #{image_path}"
            File.delete(temp_path) if File.exist?(temp_path)
            next
          else
            # Move temp file to final location
            File.rename(temp_path, image_path)
            logger.info "Downloaded and saved image: #{image_path}"
          end
          
          # Generate UUID for database record
          image_id = O14::ImageUtils.generate_uuid
          
          # Extract basic metadata from alt text and context (without GPT)
          alt_text = image_data['alt_text'] || ''
          artist = extract_artist_from_alt_text(alt_text)
          title = extract_title_from_alt_text(alt_text)
          
          # Save artwork to database with basic metadata
          artwork_data = {
            website_id: website[:id],
            gallery_id: nil, # Will be set later if needed
            exhibition_id: exhibition[:id],
            image_id: image_id,
            show_name: exhibition[:show_type] == 'inventory' ? 'inventory' : exhibition[:name],
            artist: artist,
            title: title,
            material: '', # Will be filled later if needed
            width: 0.0,
            height: 0.0,
            year: 0,
            image_url: image_url,
            image_hash: image_hash,
            source_url: exhibition[:url],
            artist_confidence: 0.5, # Default confidence
            work_confidence: 0.5, # Default confidence
            raw_content: content[0..10000], # Store first 10k chars
            llm_response: { alt_text: alt_text, extracted_manually: true, from_collection: true }.to_json
          }
          
          begin
            db[:products].insert(artwork_data)
            logger.info "Successfully saved artwork from collection: #{title} by #{artist}"
          rescue => e
            logger.error "Database error when saving artwork: #{e.class}: #{e.message}"
            logger.error "Artwork data: #{artwork_data.inspect}"
          end
        end
      else
        logger.warn "No images found or images extraction failed. Images: #{images.inspect}"
      end
      
    rescue StandardError => e
      logger.error "Error processing collection #{exhibition[:name]}: #{e.message}"
      logger.error e.backtrace.join("\n")
    end
  end

  def self.extract_artist_from_alt_text(alt_text)
    return '' if alt_text.empty?
    
    # Common patterns for artist names in alt text
    # "Artist Name - Title" or "Artist Name, Title" or "Artist Name: Title"
    if alt_text.include?(' - ')
      parts = alt_text.split(' - ')
      return parts.first.strip
    elsif alt_text.include?(', ')
      parts = alt_text.split(', ')
      return parts.first.strip
    elsif alt_text.include?(': ')
      parts = alt_text.split(': ')
      return parts.first.strip
    end
    
    # If no clear separator, try to extract first part
    words = alt_text.split(' ')
    if words.length > 1
      # Take first 2-3 words as potential artist name
      return words[0..2].join(' ')
    end
    
    alt_text
  end

  def self.extract_title_from_alt_text(alt_text)
    return '' if alt_text.empty?
    
    # Common patterns for titles in alt text
    if alt_text.include?(' - ')
      parts = alt_text.split(' - ')
      return parts[1..-1].join(' - ').strip if parts.length > 1
    elsif alt_text.include?(', ')
      parts = alt_text.split(', ')
      return parts[1..-1].join(', ').strip if parts.length > 1
    elsif alt_text.include?(': ')
      parts = alt_text.split(': ')
      return parts[1..-1].join(': ').strip if parts.length > 1
    end
    
    # If no clear separator, use the whole text as title
    alt_text
    end

    def self.generate_output_files
      websites = db[:websites].all
        
      websites.each do |website|
        output_dir = File.join('scraped_files', website[:domain].gsub('.', '_'))
        O14::ImageUtils.ensure_directory_exists(output_dir)
        # Load existing metadata if file exists
        metadata_file = File.join(output_dir, 'metadata.json')
        existing_metadata = []
        
        if File.exist?(metadata_file)
          begin
            existing_data = JSON.parse(File.read(metadata_file))
            existing_metadata = existing_data.is_a?(Array) ? existing_data : []
            logger.info "Loaded existing metadata for #{website[:domain]}: #{existing_metadata.length} products"
          rescue JSON::ParserError => e
            logger.warn "Failed to parse existing metadata for #{website[:domain]}: #{e.message}"
            existing_metadata = []
          end
        end
      
        # Get existing image hashes to avoid duplicates
        existing_hashes = existing_metadata.map { |item| item['image_hash'] }.compact.to_set
        
        # Get all products from database
        products = db[:products].where(website_id: website[:id])
    
        # Add only new products (not in existing metadata)
        new_products_count = 0
        products.each do |artwork|
        # Skip if this artwork already exists in metadata
        next if existing_hashes.include?(artwork[:image_hash])
          
        new_artwork_data = {
          "Show" => artwork[:show_name],
          "image_id" => artwork[:image_id],
          "artist" => artwork[:artist],
          "title" => artwork[:title],
          "material" => artwork[:material],
          "width" => format_dimension(artwork[:width]),
          "height" => format_dimension(artwork[:height]),
          "year" => artwork[:year],
          "image_url" => artwork[:image_url],
          "image_hash" => artwork[:image_hash],
          "source_url" => artwork[:source_url],
          "artist_confidence" => format_confidence(artwork[:artist_confidence]),
          "work_confidence" => format_confidence(artwork[:work_confidence])
        }
        
        existing_metadata << new_artwork_data
        new_products_count += 1
      end
      
      # Remove duplicates based on image_hash (keep the latest one)
      unique_metadata = existing_metadata.uniq { |item| item['image_hash'] }
      
      # Write updated metadata.json
      File.write(metadata_file, JSON.pretty_generate(unique_metadata))
      
      logger.info "Updated output for #{website[:domain]}: #{new_products_count} new products added, #{unique_metadata.length} total products"
    end
  end

  def self.get_metadata_for_image(exhibition_metadata, image_index, image_data)
    return nil unless exhibition_metadata
    
    # Handle different response structures
    if exhibition_metadata.is_a?(Array)
      # If metadata is an array, get the item at the current index
      artwork_metadata = exhibition_metadata[image_index]
    elsif exhibition_metadata.is_a?(Hash) && exhibition_metadata['products']
      # If metadata has products array, get the item at the current index
      products = exhibition_metadata['products']
      if products.is_a?(Array) && products[image_index]
        artwork_metadata = products[image_index]
      else
        # Fallback to first artwork if index is out of bounds
        artwork_metadata = products.first
      end
    elsif exhibition_metadata.is_a?(Hash) && exhibition_metadata['exhibition']
      # If metadata has exhibition structure, extract the work at current index
      exhibition_data = exhibition_metadata['exhibition']
      if exhibition_data['works'] && exhibition_data['works'].is_a?(Array)
        works = exhibition_data['works']
        if works[image_index]
          work = works[image_index]
          artwork_metadata = {
            'artist' => exhibition_data['artist'],
            'title' => work['title'],
            'material' => work['material'],
            'width' => work['width'],
            'height' => work['height'],
            'year' => work['year'],
            'artist_confidence' => work['artist_confidence'].to_f,
            'work_confidence' => work['work_confidence'].to_f
          }
        else
          # Fallback to first work if index is out of bounds
          work = works.first
          if work
            artwork_metadata = {
              'artist' => exhibition_data['artist'],
              'title' => work['title'],
              'material' => work['material'],
              'width' => work['width'],
              'height' => work['height'],
              'year' => work['year'],
              'artist_confidence' => (work['artist_confidence'] || 1.0).to_f,
              'work_confidence' => (work['work_confidence'] || 1.0).to_f
            }
          end
        end
      else
        # Fallback to exhibition level data
        artwork_metadata = {
          'artist' => exhibition_data['artist'],
          'title' => exhibition_data['title'] || '',
          'material' => exhibition_data['material'] || '',
          'width' => exhibition_data['width'] || 0.0,
          'height' => exhibition_data['height'] || 0.0,
          'year' => exhibition_data['year'] || 0,
          'artist_confidence' => (exhibition_data['artist_confidence'] || 1.0).to_f,
          'work_confidence' => (exhibition_data['work_confidence'] || 1.0).to_f
        }
      end
    else
      # If metadata is a simple hash, use it directly
      artwork_metadata = exhibition_metadata
    end
    
    # Try to extract metadata from image alt_text if artwork_metadata is incomplete
    if artwork_metadata && (artwork_metadata['title'].nil? || artwork_metadata['title'].empty?)
      alt_text = image_data['alt_text']
      if alt_text && !alt_text.empty?
        # Try to parse title from alt_text (e.g., "Dream, 2024" -> "Dream")
        if alt_text.include?(',')
          potential_title = alt_text.split(',').first.strip
          artwork_metadata['title'] = potential_title unless potential_title.empty?
        end
      end
    end
    
    artwork_metadata
    end

    def self.db
      O14::DB.get_db
    end

    def self.logger
      O14::ProjectLogger.get_logger 'INFO'
    end

  def self.format_dimension(value)
    return nil if value.nil? || value == 0.0
    
    # Convert to float and format to 1 decimal place
    formatted = value.to_f.round(1)
    
    # Remove trailing zeros and decimal point if not needed
    formatted % 1 == 0 ? formatted.to_i : formatted
  end

  def self.format_confidence(value)
    return nil if value.nil?
    
    # Convert to float and format to 2 decimal places
    formatted = value.to_f.round(2)
    
    # Remove trailing zeros and decimal point if not needed
    formatted % 1 == 0 ? formatted.to_i : formatted
  end

  def self.save_website_structure(domain, website_structure, website_url)
    existing_website = db[:websites].where(domain: domain).first
    
    if existing_website
      # Update existing record
      update_data = {}
      
      # Update URLs if found by GPT - ONLY if they were never set before (nil)
      # NEVER overwrite existing URLs (including empty strings)
      if existing_website[:collections_url].nil? && website_structure&.dig('collections_url')
        update_data[:collections_url] = website_structure['collections_url']
      end
      if existing_website[:exhibitions_url].nil? && website_structure&.dig('exhibitions_url')
        update_data[:exhibitions_url] = website_structure['exhibitions_url']
      end
      if existing_website[:artists_url].nil? && website_structure&.dig('artists_url')
        update_data[:artists_url] = website_structure['artists_url']
      end
      
      # Set empty strings for URLs that GPT didn't find ONLY if they were never set before
      # NEVER overwrite existing URLs with empty strings
      if existing_website[:collections_url].nil? && (!website_structure&.dig('collections_url') || website_structure['collections_url'].empty?)
        update_data[:collections_url] = ''
      end
      if existing_website[:exhibitions_url].nil? && (!website_structure&.dig('exhibitions_url') || website_structure['exhibitions_url'].empty?)
        update_data[:exhibitions_url] = ''
      end
      if existing_website[:artists_url].nil? && (!website_structure&.dig('artists_url') || website_structure['artists_url'].empty?)
        update_data[:artists_url] = ''
      end
      
      if update_data.any?
        db[:websites].where(domain: domain).update(update_data)
        logger.info "✅ UPDATED website structure for #{domain} with new data"
      else
        logger.info "✅ Website #{domain} already has all available data"
      end
      
      existing_website[:id]
    else
      # Create new record
      website_data = {
        domain: domain,
        collections_url: website_structure&.dig('collections_url') || '',
        exhibitions_url: website_structure&.dig('exhibitions_url') || '',
        artists_url: website_structure&.dig('artists_url') || '',
        artists_css_selector: '',
        collections_css_selector: '',
        exhibitions_css_selector: '',
        is_active: 1
      }
      website_id = db[:websites].insert(website_data)
      logger.info "✅ CREATED new website record for #{domain}"
      website_id
    end
  end

  def self.get_or_create_gallery(website_id, domain)
    existing_gallery = db[:art_galleries].where(website_id: website_id).first
    
    if existing_gallery
      logger.info "✅ Gallery already exists for #{domain}, using existing gallery ID: #{existing_gallery[:id]}"
      existing_gallery[:id]
    else
      # Create gallery record if it doesn't exist
      gallery_data = {
        website_id: website_id,
        name: "#{domain.split('.').first.capitalize} Gallery",
        address: '',
        city: '',
        is_active: 1
      }
      gallery_id = db[:art_galleries].insert(gallery_data)
      logger.info "Created gallery for #{domain} with ID: #{gallery_id}"
      gallery_id
    end
  end
end
end
