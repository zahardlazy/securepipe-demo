# Run inside the gitlab container via gitlab-rails runner (the PAT-create API is broken in this GitLab build).
user = User.find_by_username('root')
user.personal_access_tokens.active.where(name: 'dashboard-ro').each(&:revoke!)
params = { name: 'dashboard-ro', scopes: [:read_api], expires_at: 90.days.from_now.to_date }
if PersonalAccessToken.column_names.include?('organization_id') && defined?(Organizations::Organization)
  params[:organization] = Organizations::Organization.default_organization
end
token = user.personal_access_tokens.create!(params)
File.write('/tmp/dash-pat', token.token)
File.chmod(0o600, '/tmp/dash-pat')
puts "PAT-CREATED id=#{token.id} scopes=#{token.scopes.inspect} expires_at=#{token.expires_at}"
