# frozen_string_literal: true

require 'puppeteer-ruby'

module O14
  module PuppeteerBrowser
    def self.get_driver
      config = O14::Config.get_config
      headless = config.web_browser['headless']

      @@use_auth_proxy ||= false
      @@proxy_host ||= config.web_browser['proxy_host']
      @@proxy_port ||= config.web_browser['proxy_port']
      @@proxy_username ||= config.web_browser['proxy_username']
      @@proxy_password ||= config.web_browser['proxy_password']

      @@proxy ||= nil
      @@profile_dir ||= nil
      @@driver ||= begin
        options = {
          headless: headless,
          args: [
            '--user-agent=Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/86.0.4240.80 Safari/537.36',
            "--window-size=#{config.web_browser['window_width']},#{config.web_browser['window_height']}",
            '--ignoreHTTPSErrors: true'
          ]
        }
        if @@profile_dir
          O14::ProjectLogger.get_logger.debug "--user-data-dir=#{get_profile_dir_path}"
          options[:args] << "--user-data-dir=#{get_profile_dir_path}"
        end
        if @@proxy
          O14::ProjectLogger.get_logger.debug "--proxy-server=#{@@proxy[:host]}:#{@@proxy[:port]}"
          options[:args] << "--proxy-server=#{@@proxy[:host]}:#{@@proxy[:port]}"
        elsif @@use_auth_proxy
          ext_dir = create_proxy_auth_extension_dir(@@proxy_host, @@proxy_port, @@proxy_username, @@proxy_password)
          options[:args] << "--disable-extensions-except=#{ext_dir}"
          options[:args] << "--load-extension=#{ext_dir}"
        end
        options[:args] << '--blink-settings=imagesEnabled=false' if config.web_browser['disable_images']

        browser = Puppeteer.launch(**options)
        at_exit { quit_browser }
        browser
      end
    end

    def self.restart_browser
      quit_browser
      O14::ProjectLogger.get_logger.info 'Restart browser'
      get_driver
    end

    def self.quit_browser
      @@driver&.close
      @@driver = nil
    end

    def self.set_proxy(proxy)
      @@proxy = proxy
    end

    def self.set_auth_proxy(proxy)
      parts = proxy.split(":")
      if parts.size >= 2
        @@proxy_host = parts[0]
        @@proxy_port = parts[1]
        if parts.size == 4
          @@proxy_username = parts[2]
          @@proxy_password = parts[3]
        end
        @@use_auth_proxy = true
      else
        O14::ProjectLogger.get_logger.error "Invalid proxy format: #{proxy}"
      end
    end

    def self.get_proxy
      @@proxy
    end

    def self.set_profile_dir(profile_dir)
      @@profile_dir = profile_dir
    end

    def self.get_profile_dir_path
      File.expand_path(File.join(__dir__, '..', '..', 'browser_profiles', @@profile_dir), __FILE__)
    end

    def self.create_proxy_auth_extension_dir(proxy_host, proxy_port, proxy_username, proxy_password)
      extension_dir = Dir.mktmpdir("chrome_proxy_auth")
      
      # Manifest version - 2.0 - Deprecated
      manifest = <<~JSON
        {
          "version": "1.0.0",
          "manifest_version": 2,
          "name": "Chrome Proxy Auth Extension",
          "permissions": [
            "proxy",
            "tabs",
            "unlimitedStorage",
            "storage",
            "<all_urls>",
            "webRequest",
            "webRequestBlocking"
          ],
          "background": {
            "scripts": ["background.js"]
          }
        }
      JSON

      # Manifest version - 3.0
      # manifest = <<~JSON
      #   {
      #     "name": "Chrome Proxy Auth Extension",
      #     "version": "1.0.0",
      #     "manifest_version": 3,
      #     "permissions": [
      #       "proxy",
      #       "storage",
      #       "tabs",
      #       "webRequest",
      #       "webRequestBlocking"
      #     ],
      #     "host_permissions": [
      #       "<all_urls>"
      #     ],
      #     "background": {
      #       "service_worker": "background.js"
      #     },
      #     "action": {
      #       "default_title": "Chrome Proxy Auth Extension"
      #     }
      #   }
      # JSON

      # background.js for old manifest version
      background_js = <<~JS
        var config = {
          mode: "fixed_servers",
          rules: {
            singleProxy: {
              scheme: "http",
              host: "#{proxy_host}",
              port: parseInt(#{proxy_port})
            },
            bypassList: ["localhost"]
          }
        };

        chrome.proxy.settings.set({value: config, scope: "regular"}, function() {});

        function callbackFn(details) {
          return {
            authCredentials: {
              username: "#{proxy_username}",
              password: "#{proxy_password}"
            }
          };
        }

        chrome.webRequest.onAuthRequired.addListener(
          callbackFn,
          {urls: ["<all_urls>"]},
          ['blocking']
        );
      JS

      # background.js for new manifest version
      # background_js = <<~JS
      #   const config = {
      #     mode: "fixed_servers",
      #     rules: {
      #       singleProxy: {
      #         scheme: "http",
      #         host: "#{proxy_host}",
      #         port: parseInt(#{proxy_port})
      #       },
      #       bypassList: ["localhost"]
      #     }
      #   };
      #   console.log(`config - ${config}`)

      #   chrome.runtime.onInstalled.addListener(() => {
      #     console.log('chrome.runtime.onInstalled')
      #     chrome.proxy.settings.set(
      #       { value: config, scope: "regular" },
      #       function () {
      #         console.log("Proxy settings applied.");
      #       }
      #     );
      #   });

      #   chrome.webRequest.onAuthRequired.addListener(
      #     function (details) {
      #       console.log('function (details)')
      #       console.log(details)
      #       return {
      #         authCredentials: {
      #           username: "#{proxy_username}",
      #           password: "#{proxy_password}"
      #         }
      #       };
      #     },
      #     { urls: ["<all_urls>"] },
      #     ["blocking"]
      #   );
      # JS

      File.write(File.join(extension_dir, "manifest.json"), manifest)
      File.write(File.join(extension_dir, "background.js"), background_js)
      
      extension_dir
    end
  end
end
