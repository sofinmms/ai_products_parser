require 'digest'
require 'securerandom'
require 'down'
require 'fileutils'

module O14
  class ImageUtils
    def self.generate_uuid
      SecureRandom.uuid
    end

    def self.calculate_sha1_hash(image_data)
      Digest::SHA1.hexdigest(image_data)
    end

    def self.download_image(image_url, output_path)
      begin
        tempfile = Down.download(image_url)
        FileUtils.mv(tempfile.path, output_path)
        tempfile.close
        true
      rescue => e
        O14::ProjectLogger.get_logger.error "Failed to download image #{image_url}: #{e.message}"
        false
      end
    end

    def self.get_image_hash(file_path)
      return nil unless File.exist?(file_path)
      File.open(file_path, 'rb') { |f| calculate_sha1_hash(f.read) }
    end

    def self.is_duplicate?(hash, existing_hashes)
      existing_hashes.include?(hash)
    end

    def self.ensure_directory_exists(path)
      FileUtils.mkdir_p(path) unless Dir.exist?(path)
    end

    def self.clean_filename(filename)
      # Remove invalid characters and limit length
      cleaned = filename.gsub(/[^\w\-_\.]/, '_').gsub(/_+/, '_')
      cleaned = cleaned[0..100] if cleaned.length > 100
      cleaned
    end
  end
end
