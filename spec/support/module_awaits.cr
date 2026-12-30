module AdamasV2::SpecSupport::ModuleAwaits
  FIXTURES = File.expand_path("../native/fixtures/hosted_scheduler", __DIR__)

  def self.serial : Hash(String, String)
    files = {} of String => String
    %w(main.adm left.adm right.adm).each do |name|
      files[name] = File.read(File.join(FIXTURES, "module_await", name))
    end
    files
  end

  # Split at top-level declarations so both layouts exercise the same
  # worker bodies, entry point and C oracle. Only imports and exports vary.
  def self.split(name : String) : Hash(String, String)
    parts = File.read(File.join(FIXTURES, "#{name}.adm")).split(/\n(?=(?:async def|def|fun|enum) )/)
    case name
    when "parallel_await"
      parts.size.should eq(4)
      leaf, middle, chain, root = parts
      {
        "leaf.adm"   => "export #{leaf}",
        "middle.adm" => %(import "./leaf"\nexport #{middle}),
        "chain.adm"  => %(import "./middle"\nexport #{chain}),
        "main.adm"   => %(import "./chain"\n#{root}),
      }
    when "typed_elision"
      parts.size.should eq(6)
      earlier, fault, leaf, forward, sibling, root = parts
      types = %(import "./types"\n)
      {
        "types.adm"  => "export #{earlier}\nexport #{fault}",
        "leaf.adm"   => types + "export #{leaf}",
        "worker.adm" => types + %(import "./leaf"\nexport #{forward}),
        "main.adm"   => types + %(import "./worker"\n#{sibling}\n#{root}),
      }
    else
      raise ArgumentError.new("unknown await fixture #{name}")
    end
  end
end
