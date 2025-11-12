require_relative 'db'

module O14
  class DBInit
    def self.create_tables
      db = O14::DB.get_db
      
      # Create websites table - main table for 20k sites
      db.create_table? :websites do
        primary_key :id
        String :domain, null: false, unique: true
        String :collections_url
        String :exhibitions_url
        String :artists_url
        String :artists_css_selector
        String :collections_css_selector
        String :exhibitions_css_selector
        Boolean :is_with_browser, default: false
        Boolean :is_parse_by_artist_page, default: false
        Integer :is_active, default: 0
        DateTime :created_at, default: Sequel::CURRENT_TIMESTAMP
        DateTime :updated_at, default: Sequel::CURRENT_TIMESTAMP
        
        index :domain
      end
      

      
      # Create artists table - stores artist URLs and info
      db.create_table? :artists do
        primary_key :id
        foreign_key :website_id, :websites, null: false
        String :url, null: false, text: true
        String :title, size: 255
        Text :description
        Integer :is_processed, default: 0
        String :hashed_url, null: false, size: 255
        
        index :website_id
        unique :hashed_url
      end
      
      # Create collections table - stores collection URLs and info
      db.create_table? :collections do
        primary_key :id
        foreign_key :website_id, :websites, null: false
        String :url, text: true
        String :title, size: 255
        Text :description
        Integer :is_processed, default: 0
        String :hashed_url, null: false, size: 255
        
        index :website_id
        unique :hashed_url
      end
      
      # Create exhibitions table - stores exhibition URLs and info
      db.create_table? :exhibitions do
        primary_key :id
        foreign_key :website_id, :websites, null: false
        String :url, null: false, text: true
        String :title, size: 255
        Text :description
        Integer :is_processed, default: 0
        String :hashed_url, null: false, size: 255
        
        index :website_id
        index :hashed_url
      end
      
      # Create art_galleries table - simplified for basic info only
      db.create_table? :art_galleries do
        primary_key :id
        foreign_key :website_id, :websites
        String :name, size: 255
        String :address, size: 255
        String :city, size: 255
        Integer :is_active, default: 0
      end
      
      # Create art_exhibitions table
      db.create_table? :art_exhibitions do
        primary_key :id
      end
      
      # Create products table
      db.create_table? :products do
        primary_key :id
        foreign_key :website_id, :websites
        foreign_key :artist_id, :artists
        String :show_name, size: 255
        String :artist, size: 255
        String :title, size: 255
        String :material, size: 255
        String :width, size: 255
        String :height, size: 255
        String :year, size: 255
        String :image_url, text: true
        String :image_hash, text: true
        String :source_url, text: true
        String :hashed_source_url, size: 32
        Float :artist_confidence
        Float :work_confidence
        Text :raw_content
        Text :llm_response
        Text :parsing_errors
        Integer :is_processed, default: 0
      end
      
      puts "Database tables created successfully"
    end
  end
end
