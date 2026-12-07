require 'base64'
require 'json'
require 'net/http'
require 'openssl'
require 'uri'

key_path, profile_id, output_path = ARGV
abort 'Invalid App Store provisioning profile identifier' unless profile_id.match?(/\A[a-z0-9-]+\z/i)

private_key = OpenSSL::PKey.read(File.binread(key_path))
now = Time.now.to_i
header = { alg: 'ES256', kid: ENV.fetch('ASC_KEY_ID'), typ: 'JWT' }
claims = { iss: ENV.fetch('ASC_ISSUER_ID'), iat: now, exp: now + 300, aud: 'appstoreconnect-v1' }
unsigned_token = [header, claims].map { |part| Base64.urlsafe_encode64(JSON.generate(part), padding: false) }.join('.')
signed_token = OpenSSL::ASN1.decode(private_key.sign('SHA256', unsigned_token)).value
# JWT's ES256 signature is the two fixed-width integers, rather than their DER sequence.
signature = signed_token.map { |integer| integer.value.to_s(2).rjust(32, "\0") }.join
token = [unsigned_token, Base64.urlsafe_encode64(signature, padding: false)].join('.')

uri = URI("https://api.appstoreconnect.apple.com/v1/profiles/#{profile_id}")
request = Net::HTTP::Get.new(uri)
request['Authorization'] = "Bearer #{token}"
response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 30) do |http|
  http.request(request)
end
unless response.is_a?(Net::HTTPSuccess)
  abort "Apple declined the profile download (HTTP #{response.code}). Upload the existing .mobileprovision as IOS_PROVISIONING_PROFILE_BASE64."
end

attributes = JSON.parse(response.body).fetch('data').fetch('attributes')
abort 'Apple returned an inactive or non-App Store provisioning profile' unless
  attributes['profileState'] == 'ACTIVE' && attributes['profileType'] == 'IOS_APP_STORE'

File.binwrite(output_path, Base64.strict_decode64(attributes.fetch('profileContent')))
