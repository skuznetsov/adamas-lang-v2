require "json"
require "option_parser"
require "../../src/adamas_v2"
require "./source_closure_candidate_tree/secure_io"
require "./source_closure_candidate_tree/schema_identity"
require "./source_closure_candidate_tree/model"
require "./source_closure_candidate_tree/member_serializer"
require "./source_closure_candidate_tree/capture_runner"

module CandidateSourceClosureTreeCLI
  extend self

  private struct Options
    getter repo_root : String
    getter verified_view : String
    getter view_sha256 : String
    getter output_dir : String
    getter manifest_sha256 : String
    getter closure_sha256 : String
    getter head : String
    getter pin_version : String
    getter pin_commit : String
    getter pin_tree : String
    getter schema_sha256 : String
    getter member_order : Int32?
    getter candidate_schema_id : String?

    def initialize(
      @repo_root : String,
      @verified_view : String,
      @view_sha256 : String,
      @output_dir : String,
      @manifest_sha256 : String,
      @closure_sha256 : String,
      @head : String,
      @pin_version : String,
      @pin_commit : String,
      @pin_tree : String,
      @schema_sha256 : String,
      @member_order : Int32?,
      @candidate_schema_id : String?,
    )
    end
  end

  def run : Int32
    raw_options = {
      "repo-root"       => "",
      "verified-view"   => "",
      "view-sha256"     => "",
      "output-dir"      => "",
      "manifest-sha256" => "",
      "closure-sha256"  => "",
      "head"            => "",
      "pin-version"     => "",
      "pin-commit"      => "",
      "pin-tree"        => "",
      "schema-sha256"   => "",
      "member-order"    => "",
    }
    candidate_schema_id : String? = nil
    help_requested = false

    OptionParser.parse do |parser|
      parser.banner = "Usage: source_closure_candidate_tree --repo-root PATH --verified-view PATH --view-sha256 HEX --output-dir PATH --manifest-sha256 HEX --closure-sha256 HEX --head HEX --pin-version VERSION --pin-commit HEX --pin-tree HEX --schema-sha256 HEX [--candidate-schema-id ID] [--member-order N]"
      parser.on("--repo-root PATH", "Canonical repository root") { |value| raw_options["repo-root"] = value }
      parser.on("--verified-view PATH", "Caller-sealed manifest view") { |value| raw_options["verified-view"] = value }
      parser.on("--view-sha256 HEX", "Exact verified-view byte digest") { |value| raw_options["view-sha256"] = value }
      parser.on("--output-dir PATH", "Fresh no-clobber artifact directory") { |value| raw_options["output-dir"] = value }
      parser.on("--manifest-sha256 HEX", "Expected manifest digest") { |value| raw_options["manifest-sha256"] = value }
      parser.on("--closure-sha256 HEX", "Expected source-closure digest") { |value| raw_options["closure-sha256"] = value }
      parser.on("--head HEX", "Expected source HEAD") { |value| raw_options["head"] = value }
      parser.on("--pin-version VERSION", "Expected pinned Crystal version") { |value| raw_options["pin-version"] = value }
      parser.on("--pin-commit HEX", "Expected pinned Crystal commit") { |value| raw_options["pin-commit"] = value }
      parser.on("--pin-tree HEX", "Expected pinned Crystal tree") { |value| raw_options["pin-tree"] = value }
      parser.on("--schema-sha256 HEX", "Expected candidate schema-map digest") { |value| raw_options["schema-sha256"] = value }
      parser.on("--candidate-schema-id ID", "Explicit closed candidate schema identity (default v4)") { |value| candidate_schema_id = value }
      parser.on("--member-order N", "Capture exactly one verified member as a probe") { |value| raw_options["member-order"] = value }
      parser.on("-h", "--help", "Show usage") do
        puts parser
        help_requested = true
      end
    end
    return 0 if help_requested

    required = raw_options.reject { |key, _value| key == "member-order" }
    if required.any? { |_key, value| value.empty? }
      raise CandidateSourceClosureTree::InputError.new("all capture identity and path options are required")
    end

    member_order = if raw_options["member-order"].empty?
                     nil
                   else
                     raw_options["member-order"].to_i?
                   end
    if !raw_options["member-order"].empty? && member_order.nil?
      raise CandidateSourceClosureTree::InputError.new("member order must be a bounded decimal integer")
    end

    options = Options.new(
      raw_options["repo-root"],
      raw_options["verified-view"],
      raw_options["view-sha256"],
      raw_options["output-dir"],
      raw_options["manifest-sha256"],
      raw_options["closure-sha256"],
      raw_options["head"],
      raw_options["pin-version"],
      raw_options["pin-commit"],
      raw_options["pin-tree"],
      raw_options["schema-sha256"],
      member_order,
      candidate_schema_id,
    )
    identity = CandidateSourceClosureTree::CaptureIdentity.new(
      options.manifest_sha256,
      options.closure_sha256,
      options.head,
      options.pin_version,
      options.pin_commit,
      options.pin_tree,
      options.schema_sha256,
      options.candidate_schema_id,
    )
    view = CandidateSourceClosureTree::VerifiedView.load(options.verified_view, options.view_sha256, identity)
    summary = CandidateSourceClosureTree::CaptureRunner.new(
      options.repo_root,
      options.output_dir,
      view,
      options.member_order,
    ).run
    puts(JSON.build { |json| summary.to_json(json) })
    if summary.status.in?("Complete", "ProbePublished")
      0
    else
      1
    end
  rescue error : Exception
    STDERR.puts("candidate tree capture refused: #{error.message || error.class.name}")
    2
  end
end

exit CandidateSourceClosureTreeCLI.run
