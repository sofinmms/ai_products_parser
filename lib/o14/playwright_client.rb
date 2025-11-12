require 'playwright'

module O14
  class PlaywrightClient
    def self.get_page_content(url)
      logger = O14::ProjectLogger.get_logger
      logger.info "Playwright: Starting to fetch JS page: #{url}"
      
      begin
        Playwright.create(playwright_cli_executable_path: 'npx playwright') do |browser|
          page = browser.new_page
          
          # Set user agent
          page.set_extra_http_headers({
            'User-Agent' => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36'
          })
          
          # Navigate to page and wait for content to load
          logger.info "Playwright: Navigating to #{url}"
          page.goto(url)
          
          # Wait for potential dynamic content
          page.wait_for_timeout(2000)
          
          # Get page content
          content = page.content
          logger.info "Playwright: Successfully fetched page. Content length: #{content.length} characters"
          
          content
        end
      rescue => e
        logger.error "Playwright: Error fetching JS page #{url}: #{e.message}"
        logger.error "Playwright: Full error backtrace: #{e.backtrace.join("\n")}"
        nil
      end
    end
    
    def self.is_js_page?(url)
      # Simple heuristic to detect if page might need JS
      # In real implementation, you might want to try Mechanize first
      # and fall back to Playwright if it fails or returns minimal content
      false
    end
  end
end
