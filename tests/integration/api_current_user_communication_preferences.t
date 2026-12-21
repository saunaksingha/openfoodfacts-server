#!/usr/bin/perl -w

use ProductOpener::PerlStandards;

use Test2::V0;
use ProductOpener::APITest qw/:all/;
use ProductOpener::Test qw/remove_all_users/;
use ProductOpener::TestDefaults qw/:all/;
use ProductOpener::Config2;

wait_application_ready(__FILE__);

# This integration test must never contact the real Brevo service.
die "Brevo API key must be unset for this test"
	if $ProductOpener::Config2::brevo_api_key;

remove_all_users();

my $ua = new_client();

my %create_user_args = (%default_user_form, email => 'bob@example.com',);

create_user($ua, \%create_user_args);

my $anon_ua = new_client();

my $path = '/api/v3/current-user/communication-preferences';

my $tests_ref = [
	{
		test_case => 'get-not-authenticated',
		method => 'GET',
		path => $path,
		ua => $anon_ua,
		expected_status_code => 401,
		response_content_must_match => 'authentication_required',
	},
	{
		test_case => 'patch-not-authenticated',
		method => 'PATCH',
		path => $path,
		ua => $anon_ua,
		headers_in => {'Content-Type' => 'application/json'},
		body => '{"topics":{"newsletter":false}}',
		expected_status_code => 401,
		response_content_must_match => 'authentication_required',
	},
	{
		test_case => 'get-provider-not-configured',
		method => 'GET',
		path => $path,
		ua => $ua,
		expected_status_code => 503,
		response_content_must_match => 'communication_preferences_unavailable',
	},
	{
		test_case => 'patch-provider-not-configured',
		method => 'PATCH',
		path => $path,
		ua => $ua,
		headers_in => {'Content-Type' => 'application/json'},
		body => '{"topics":{"newsletter":false}}',
		expected_status_code => 503,
		response_content_must_match => 'communication_preferences_unavailable',
	},
	{
		test_case => 'patch-invalid-body',
		method => 'PATCH',
		path => $path,
		ua => $ua,
		headers_in => {'Content-Type' => 'application/json'},
		body => '[]',
		expected_status_code => 400,
		response_content_must_match => 'invalid_type_must_be_object',
	},
	{
		test_case => 'communication-preferences-options',
		method => 'OPTIONS',
		path => $path,
		expected_type => 'none',
		expected_status_code => 204,
	},
	{
		test_case => 'current-user-permissions-regression',
		method => 'GET',
		path => '/api/v3/current-user/permissions',
		ua => $ua,
		expected_status_code => 200,
		response_content_must_match => 'user_found',
	},
];

execute_api_tests(__FILE__, $tests_ref);

done_testing();
