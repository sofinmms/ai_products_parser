module O14
  autoload :Config, 'o14/config'
  autoload :ProjectLogger, 'o14/project_logger'
  autoload :OpenAIClient, 'o14/openai_client'
  autoload :ImageUtils, 'o14/image_utils'
  autoload :PlaywrightClient, 'o14/playwright_client'
  autoload :DB, 'o14/db'
  autoload :DBInit, 'o14/db_init'
  autoload :ExceptionHandler, 'o14/exception_handler'
  autoload :PuppeteerBrowser, 'o14/puppeteer_browser'

  @config = O14::Config.get_config
end

