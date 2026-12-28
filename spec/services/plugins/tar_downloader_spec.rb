# frozen_string_literal: true

require "rails_helper"
require "tmpdir"

RSpec.describe Plugins::TarDownloader do
  it "skips the LLM integration before copying any files when RubyLLM is absent" do
    hide_const("RubyLLM")
    downloader = described_class.new(tag: "2.2.7")

    Dir.mktmpdir do |dir|
      root = Pathname.new(dir)
      allow(Rails).to receive(:root).and_return(root)
      source = root.join("tmp/extracted-#{downloader.namespace}/plugins/llm")
      FileUtils.mkdir_p(source)
      source.join("api.rb").write("raise 'Unexpected load of the LLM package'")

      downloader.copy_folders_to_destination

      expect(root.join("app/services/message_apis/llm")).not_to exist
      expect(AppPackage.exists?(name: "Llm")).to be(false)
    end
  end
end
