require_relative "lib/rojson/version"

Gem::Specification.new do |spec|
  spec.name = "rojson"
  spec.version = ROJSON::VERSION
  spec.summary = "Reads and writes .rojson files"
  spec.description = "Stores and transports data in .rojson files. Each field name is written once, and you can open only the fields you need."
  spec.authors = ["Renato Oliva"]
  spec.homepage = "https://rojson.org"
  spec.license = "MIT"
  spec.files = Dir["lib/**/*.rb", "sig/**/*.rbs", "README.md", "LICENSE", base: __dir__]
  spec.require_paths = ["lib"]
  spec.required_ruby_version = ">= 3.2"
  spec.metadata = {
    "documentation_uri" => "https://rojson.org/ruby",
    "source_code_uri" => "https://github.com/rojson-org/rojson",
    "bug_tracker_uri" => "https://github.com/rojson-org/rojson/issues",
    "rubygems_mfa_required" => "true",
  }
end
