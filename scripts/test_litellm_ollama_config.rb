# frozen_string_literal: true

require 'yaml'

# Verify the public model alias and native tool adapter in both runtime configs
# without loading secrets, contacting providers or restarting any services.
%w[litellm-config.yaml litellm-config-prod.yaml].each do |filename|
  path = File.expand_path("../#{filename}", __dir__)
  models = YAML.safe_load(File.read(path)).fetch('model_list')
  candidates = models.select { |entry| entry['model_name'] == 'nemotron-3-nano:4b' }
  abort "#{filename}: expected exactly one Nemotron alias" unless candidates.size == 1

  entry = candidates.first
  params = entry.fetch('litellm_params')
  abort "#{filename}: wrong Ollama adapter" unless params['model'] == 'ollama_chat/nemotron-3-nano:4b'
  abort "#{filename}: wrong Ollama API base" unless params['api_base'] == 'http://ollama:11434'
  abort "#{filename}: expected 8192 context tokens" unless params['num_ctx'] == 8192
  abort "#{filename}: missing native tool capability" unless entry.fetch('model_info')['supports_function_calling'] == true
  puts "PASS: #{filename}: alias, native tools, context 8192"
end
