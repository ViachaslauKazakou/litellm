# frozen_string_literal: true

require 'yaml'

%w[litellm-config.yaml litellm-config-prod.yaml].each do |filename|
  models = YAML.safe_load(File.read(File.expand_path("../#{filename}", __dir__))).fetch('model_list')
  aliases = models.select { |entry| entry['model_name'] == 'gpt-realtime-2.1-mini' }
  abort "#{filename}: expected one Realtime TTS alias" unless aliases.size == 1

  entry = aliases.first
  params = entry.fetch('litellm_params')
  abort "#{filename}: wrong model" unless params['model'] == 'openai/gpt-realtime-2.1-mini'
  abort "#{filename}: wrong mode" unless entry.fetch('model_info')['mode'] == 'realtime'
  { 'input_cost_per_token' => 6.0e-7, 'output_cost_per_token' => 2.4e-6,
    'input_cost_per_audio_token' => 1.0e-5, 'output_cost_per_audio_token' => 2.0e-5 }.each do |key, value|
    abort "#{filename}: unexpected pricing #{key}" unless params[key] == value
  end
  abort "#{filename}: existing Live model missing" unless models.any? { |model| model['model_name'] == 'gpt-live-1.2' }
  puts "PASS: #{filename}: Realtime TTS alias, mode, pricing and existing Live"
end
