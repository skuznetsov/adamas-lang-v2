module AdamasV2
  module SpecSupport
    def self.toolchain_manifest_path : String
      repository_root = File.expand_path("../..", __DIR__)
      configured = ENV["ADAMAS_TEST_TOOLCHAIN_MANIFEST"]?
      selected = if configured
                  File.expand_path(configured, repository_root)
                else
                  File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__)
                end
      File.realpath(selected)
    end
  end
end
