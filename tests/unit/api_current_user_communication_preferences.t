use ProductOpener::PerlStandards;
use Test2::V0;
use JSON::MaybeXS qw/decode_json/;
use JSON ();

use ProductOpener::API qw/get_initialized_response/;
use ProductOpener::APICurrentUser qw/current_user_api/;

my @cases = (
	{
		desc => 'Read authenticated user preferences',
		status => 200,
		calls => [["GET", 'bob@example.com']],
		result => "communication_preferences_found",
	},
	{
		desc => 'Update authenticated user preferences',
		request => {api_method => "PATCH"},
		status => 200,
		calls => [["PATCH", 'bob@example.com', decode_json('{"topics":{"newsletter":false}}')]],
		result => "communication_preferences_updated",
	},
	{
		desc => 'Authentication required',
		request => {user_id => undef},
		status => 401,
		error => "authentication_required",
		calls => [],
	},
	{
		desc => 'Unverified email',
		unverified => 1,
		status => 403,
		error => "communication_preferences_verified_email_required",
		calls => [],
	},
	{
		desc => 'Cross-origin session request',
		origin => "https://example.com",
		status => 403,
		error => "communication_preferences_invalid_origin",
		calls => [],
	},
	{
		desc => 'Unsupported content type',
		request => {api_method => "PATCH"},
		content_type => "text/plain",
		status => 415,
		error => "communication_preferences_json_required",
		calls => [],
	},
	{
		desc => 'Unsupported permissions update',
		request => {
			api_method => "PATCH",
			current_user_sub_action => "permissions",
		},
		status => 405,
		error => "invalid_api_method",
		calls => [],
	},
	{
		desc => 'Unexpected path suffix',
		request => {
			components => ["api", "v3", "current-user", "communication-preferences", "extra"],
		},
		status => 404,
		error => "invalid_api_action",
		calls => [],
	},
	{
		desc => 'Suppressed subscription',
		request => {api_method => "PATCH"},
		provider_result => {status => "subscription_blocked"},
		status => 409,
		error => "communication_preferences_subscription_blocked",
		calls => [["PATCH", 'bob@example.com', decode_json('{"topics":{"newsletter":false}}')]],
	},
);

foreach my $case_ref (@cases) {

	subtest $case_ref->{desc} => sub {

		my @calls;

		my $preferences_ref = decode_json('{"topics":{"newsletter":false},"email_blocklisted":false}');

		my $mocked_keycloak = mock 'ProductOpener::Keycloak' => (
			override => [
				new => sub {
					return bless {}, 'ProductOpener::Keycloak';
				},
				find_keycloak_user_by_username => sub {
					return {
						username => "tests",
						email => 'bob@example.com',
						emailVerified => $case_ref->{unverified} ? JSON::false : JSON::true,
						enabled => JSON::true,
					};
				},
			],
		);

		my $mocked_api = mock 'ProductOpener::APICurrentUser' => (
			override => [
				get_oidc_implementation_level => sub {
					return 5;
				},
				get_http_request_header => sub ($header) {
					if ($header eq "Origin") {
						return $case_ref->{origin};
					}
					if ($header eq "Content-Type") {
						return $case_ref->{content_type} // "application/json";
					}
					return;
				},
				get_communication_preferences => sub ($email) {
					push @calls, ["GET", $email];
					return {
						status => "ok",
						preferences => $preferences_ref,
					};
				},
				update_communication_preferences => sub ($email, $patch_ref) {
					push @calls, ["PATCH", $email, $patch_ref];
					return $case_ref->{provider_result} // {
						status => "ok",
						preferences => $preferences_ref,
					};
				},
			],
		);

		my $request_ref = {
			api_response => get_initialized_response(),
			api_version => 3,
			api_action => "current_user",
			api_method => "GET",
			current_user_sub_action => "communication-preferences",
			components => ["api", "v3", "current-user", "communication-preferences"],
			user_id => "tests",
			formatted_subdomain => "http://world.openfoodfacts.localhost",
			body_json => decode_json('{"topics":{"newsletter":false}}'),
			%{$case_ref->{request} // {}},
		};

		current_user_api($request_ref);

		my $response_ref = $request_ref->{api_response};

		is($response_ref->{status_code} // 200, $case_ref->{status}, 'Expected HTTP status');

		is(\@calls, $case_ref->{calls}, 'Expected service calls');

		if ($case_ref->{status} == 200) {
			is($response_ref->{result}{id}, $case_ref->{result}, 'Expected result');
			is($response_ref->{preferences}, $preferences_ref, 'Expected preferences');
		}
		else {
			is($response_ref->{errors}[0]{message}{id}, $case_ref->{error}, 'Expected error');
		}
	};
}

done_testing();
