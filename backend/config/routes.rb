Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check
  # Sidekiq dashboard (password in .env, see config/initializers/sidekiq.rb)
  mount Sidekiq::Web => "/sidekiq" if defined?(Sidekiq::Web)
  scope :api, module: :api, as: :api, defaults: { format: :json } do
    resource :session, only: %i[show create destroy] do
      patch :password
      patch :orders_columns
      patch :table_columns
    end
    resources :users, only: %i[index create update destroy] do
      post :reset_password, on: :member
    end
    resource :dashboard, only: :show, controller: :dashboard
    resource :stats, only: :show, controller: :stats do
      get :supplier_orders
      get :ytd_orders
      get :ai_summary
      post :ai_summary, action: :refresh_ai_summary
    end
    resource :activity, only: :show, controller: :activity do
      post :read
    end

    resources :uploads, only: %i[index show create] do
      get :history, on: :collection
      get :compare, on: :collection
      member do
        get :changes
        get :all_changes
        get :address_changes
        get :moq_alerts
        get "moq_alerts/export", action: :moq_alerts_export
        get :problems
        get :rows
        get :sheet
        get :download
        post :retry_notification
      end
    end

    resources :orders, only: :index do
      get :history, on: :member
      resource :vendor_order, only: %i[show create], controller: :vendor_orders do
        post :preview
        post :preview_letter
      end
      resources :deliveries, only: :create, controller: :order_deliveries
      resources :merges, only: %i[create destroy], controller: :order_merges
      collection do
        get :summary
        get :by_po
        get :by_part
        get :po_summary
        get :part_summary
        get :part_ledger
        get :parts_summary
        get :fulfilment
        get :fulfilment_lines
        get :po_groups
        get :ship_to_alerts
      end
    end
    resources :order_deliveries, only: :destroy do
      post :import, on: :collection
      get :dispatch_sheet, on: :collection
    end
    # SASH India / SASH Inc invoices (Orders → Actions; the Invoices page lists them): preview, save, remove, download the file.
    resources :invoices, only: %i[index show create destroy] do
      post :preview, on: :collection
      get :lookup, on: :collection
      get :download, on: :member
      get :sheet, on: :member
    end
    resources :manual_orders, only: %i[show create update destroy] do
      get :fields, on: :collection
    end
    # Purchase orders page: every vendor PO, and uploading a vendor PO list.
    # Example .xlsx files for the uploads (the columns each reads, sample rows for a PO / part).
    get "examples/:kind", to: "examples#show", as: :example
    resources :purchase_orders, only: :index do
      post :import, on: :collection
      post :import_received, on: :collection
      post :override, on: :collection
    end
    # Rows of uploaded vendor PO lists / Purchase Received files not recorded (Purchase orders → Import issues).
    resources :purchase_issues, only: :index do
      member do
        post :dismiss
        post :reopen
        post :link_vendor
        post :create_vendor
      end
    end
    resources :vendor_orders, only: :update do
      member do
        get :pdf
        get :letter
        get :email
        post :regenerate
        post :receipts, action: :add_receipt
        delete "receipts/:receipt_id", action: :remove_receipt
      end
    end
    # Delete a placed PO (admin only): removes the placement, its vendor orders and their saved PDFs, freeing the Qty.
    delete "vendor_order_placements/:id", to: "vendor_orders#destroy_placement"
    resources :vendors, only: %i[index show create update] do
      post :import, on: :collection
      get :tags, on: :collection # supplier tags to choose from (point 11)
      resources :products, only: %i[index create update destroy], controller: :vendor_products
    end
    # Every vendor's parts with their "Available" tick, vendor-wise (Products page, Available parts tab).
    resources :available_parts, only: :index
    # Help page: topics (config/help_topics.yml), each as a PDF, and each topic's video (admins upload).
    get "help", to: "help#index"
    get "help/images/:name", to: "help#image", as: :help_image
    get "help/:topic/pdf", to: "help#pdf", as: :help_pdf, defaults: { format: :pdf }
    get "help/:topic/video", to: "help#video", as: :help_video
    get "help/:topic/captions", to: "help#captions", as: :help_captions
    post "help/:topic/video", to: "help#upload_video"
    delete "help/:topic/video", to: "help#remove_video"

    # Business settings (Admin Settings, admins).
    get "settings", to: "settings#index"
    patch "settings", to: "settings#update"
    post "settings/po_preview", to: "settings#po_preview"
    # Deere portal sync: status, "Sync now" (Admin Settings, the Deere sync popup) and the SMS OTP it waits for.
    resource :portal_sync, only: %i[show create], controller: :portal_sync do
      post :otp
    end
    resources :products, only: %i[index create update] do
      member do
        get :vendors
        get :insight
        post :insight, action: :refresh_insight
      end
      # Order summary (Products page): Firm / Addition / Forecast per part and day, and the same as .xlsx.
      collection do
        get :order_summary
        get "order_summary/export", action: :order_summary_export
        get :thumbnails
      end
      # Photos of the part: upload (several files), view one, remove one.
      resources :images, only: %i[create show destroy], controller: :product_images
    end
    resources :import_issues, only: :index do
      member do
        post :resolve
        post :dismiss
        post :reopen
        post :delete_part
        post :link_vendor
        post :create_vendor
      end
    end
    resources :product_conflicts, only: [] do
      post :resolve, on: :member
    end
    # RFQs (only users with RFQ access): the JDSN RFQ list, uploading a dump, the RFQ sync and its SMS OTP.
    # Ask AI: the user's conversations with the AI assistant, a new question, the next question, removing one.
    resources :assistant, only: %i[index show create destroy], controller: :assistant do
      post :ask, on: :member
      post :feedback, on: :member
    end
    # Commodity letters for new SASH part numbers (RFQs page, users with RFQ access).
    resources :rfq_commodities, only: %i[index create update destroy]
    # Part categories of the RFQ tracker: the fixed list an RFQ's Part category is picked from.
    resources :rfq_categories, only: %i[index create update destroy]
    # Suppliers of an RFQ's parts (point 11): suggestions, what each supplier would get, Send to suppliers.
    get "rfqs/:id/suppliers", to: "rfq_suppliers#show", as: :rfq_suppliers
    post "rfqs/:id/suppliers/preview", to: "rfq_suppliers#preview", as: :rfq_suppliers_preview
    post "rfqs/:id/suppliers/send", to: "rfq_suppliers#deliver", as: :rfq_suppliers_send
    resources :rfqs, only: %i[index show update] do
      member do
        post :details
        post :request_drawing
        post :cancel_request
        get :line_items
        get "drawings/:drawing_id", action: :drawing, as: :drawing
        post "drawings/:drawing_id/sanitise", action: :sanitise_drawing, as: :sanitise_drawing
        get "drawings/:drawing_id/sanitised", action: :sanitised_drawing, as: :sanitised_drawing
        get "standards/:standard_id", action: :standard, as: :standard
        patch "standards/:standard_id", action: :update_requirement, as: :update_requirement
        get :sheet
        patch "lines/:line_id", action: :update_line, as: :line
        get "lines/:line_id/image", action: :line_image, as: :line_image
        get :log, action: :change_log
        post :shop_lookup
        post :shop_price
        get :working_sheet
        get :pack
        get :supplier_pack
        get "supplier_pack/check", action: :supplier_pack_check, as: :supplier_pack_check
        post :decisions
        post :undo_quote_submitted
      end
      collection do
        post :import
        get :sync, action: :sync_status
        post :sync
        post "sync/otp", action: :otp
        post :shop_prices
        get :folder
      end
    end
  end
end
