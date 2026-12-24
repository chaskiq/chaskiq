# frozen_string_literal: true

module Mutations
  class CreateUrlUpload < GraphQL::Schema::Mutation
    class CreateUrlUploadInput < GraphQL::Schema::InputObject
      description "File information required to prepare a direct upload"

      argument :url, String, "remote Url file", required: true
    end

    argument :input, CreateUrlUploadInput, required: true

    class UrlUpload < GraphQL::Schema::Object
      description "Represents direct upload credentials"

      field :url, String, "Upload URL", null: false
      field :service_url, String, "Service URL", null: false
      field :headers, String,
            "HTTP request headers (JSON-encoded)",
            null: false
      field :blob_id, ID, "Created blob record ID", null: false
      field :signed_blob_id, ID,
            "Created blob record signed ID",
            null: false
    end

    field :direct_upload, UrlUpload, null: false

    def resolve(input:)
      DirectUploadGrant.principal(request: context[:request], agent: context[:current_user], app: context[:app])
      blob = Tempfile.create("url-upload", binmode: true) do |file|
        PublicUrlFetcher.get(input.url) { |response| response.read_body(file) }
        file.rewind
        ActiveStorage::Blob.create_and_upload!(io: file, filename: File.basename(file.path), identify: false)
      end
      ActiveStorage::Current.url_options = { host: Chaskiq::Config.fetch("HOST", nil) }

      {
        direct_upload: {
          url: blob.service_url_for_direct_upload,
          service_url: Rails.application.routes.url_helpers.rails_blob_path(blob),
          # NOTE: we pass headers as JSON since they have no schema
          headers: blob.service_headers_for_direct_upload.to_json,
          blob_id: blob.id,
          signed_blob_id: blob.signed_id
        }
      }
    rescue PublicUrlFetcher::Error, DirectUploadGrant::Error => e
      raise GraphQL::ExecutionError, e.message
    end
  end
end
