use ProductOpener::PerlStandards;
use Test2::V0;
use HTTP::Response;
use HTTP::Headers;
use JSON;
use Test::Fake::HTTPD qw/run_http_server/;
use ProductOpener::Brevo
	qw($brevo_api_key $list_id add_contact_to_list get_brevo_contact create_brevo_contact update_brevo_contact);
use ProductOpener::APITest qw/:all/;
use ProductOpener::Test qw/:all/;
use File::Temp ();

no warnings qw(experimental::signatures);

# Stores what will be sent to the mocked Brevo API
my $request_headers;
my $request_content;
my $request_method;
my $request_url;

# Mock needed functions to simulate the Brevo API
sub do_mock ($brevo_api_key, $list_id, $code, $msg, $response) {
	# reset results holders
	$request_headers = undef;
	$request_content = undef;
	$request_method = undef;
	$request_url = undef;

	# Mock $ProductOpener::Brevo::get_brevo_api_key
	my $mocked_brevo = mock 'ProductOpener::Brevo' => (
		override => [
			'get_brevo_api_key' => sub {
				return $brevo_api_key;
			},
			'get_list_id' => sub {
				return $list_id;
			},
		],
	);

	# Mock LWP::UserAgent to check our request parameters to brevo are correct and simulate a success
	my $mocked_ua = mock 'LWP::UserAgent' => (
		override => [
			'request' => sub {
				my ($self, $request) = @_;
				# store sent request to verify it in test
				$request_headers = $request->headers();
				$request_content = $request->content;
				$request_method = $request->method;
				$request_url = $request->uri->as_string;
				return HTTP::Response->new($code, $msg, HTTP::Headers->new(), $response);
			}
		]
	);
	return ($mocked_ua, $mocked_brevo);
}
# unmocking
sub do_unmock (@mocks) {
	foreach my $mock (@mocks) {
		$mock = undef;
	}
	return;
}

# we use same values for tests
my $expected_headers = {
	'::std_case' => {'api-key' => 'Api-Key'},
	'accept' => 'application/json',
	'api-key' => 'abcdef1234',
	'content-length' => 135,
	'content-type' => 'application/json',
};
my $expected_content = {
	email => 'abc@example.com',
	attributes => {USERID => 'elly', COUNTRY => 'world', LANGUAGE => 'en', NOM => 'Elly Roger'},
	listIds => ["123456789"],
};

# Test the add_contact_to_list function
{
	my @mocks = do_mock("abcdef1234", "123456789", "200", "OK", '{"status": "success"}');

	# Call the function
	my $result = add_contact_to_list('abc@example.com', 'elly', 'world', 'en', 'Elly Roger');

	is($result, 1, 'Contact added successfully');

	# Verify what we have sent to Brevo
	is($request_headers, $expected_headers, 'Verify request headers for good request');
	is(decode_json($request_content), $expected_content, 'Verify request content for good request');

	do_unmock(@mocks);

}

# Test with a bad response
{
	my @mocks = do_mock("abcdef1234", "123456789", "500", "Internal Server Error", '{"status": "error"}');

	# Call the function
	my $result = add_contact_to_list('abc@example.com', 'elly', 'world', 'en', "Elly Roger");

	is($result, 0, 'Contact not added due to bad response');
	# Verify the sent data structures using is
	is($request_headers, $expected_headers, 'Verify request headers for bad request');
	is(decode_json($request_content), $expected_content, 'Verify request content for bad request');

	do_unmock(@mocks);
}

# test everything ok without a key
{
	my @mocks = do_mock(undef, "123456789", "200", "OK", '{"status": "success"}');

	# Call the function
	my $result = add_contact_to_list('abc@example.com', 'elly', 'world', 'english', 'Elly Roger');

	is($result, -1, 'API not called due to no key');
	# Verify the sent data structures using is
	is($request_headers, undef, 'Verify no brevo call for no key');
	is($request_content, undef, 'Verify no brevo call for no key (content)');

	do_unmock(@mocks);
}

# Retrieve existing contact preferences.
{
	my @mocks = do_mock("abcdef1234", "10", "200", "OK",
		'{"listIds":[10,20],"listUnsubscribed":[20],"emailBlacklisted":false}');

	my $result_ref = get_brevo_contact('abc+test@example.com');

	is(
		$result_ref,
		{
			status => "ok",
			contact => decode_json('{"listIds":[10,20],"listUnsubscribed":[20],"emailBlacklisted":false}'),
		},
		'Retrieve existing contact'
	);

	is($request_method, "GET", 'Retrieve contact using GET');

	is(
		$request_url,
		'https://api.brevo.com/v3/contacts/abc%2Btest%40example.com?identifierType=email_id',
		'Email identifier is URL encoded'
	);

	do_unmock(@mocks);
}

# Create a contact without overwriting an existing contact.
{
	my @mocks = do_mock("abcdef1234", "10", "201", "Created", '{"id":123}');

	is(create_brevo_contact('abc@example.com', [10]), {status => "ok"}, 'Create contact');

	is($request_method, "POST", 'Create contact using POST');

	is(
		decode_json($request_content),
		decode_json('{"email":"abc@example.com","listIds":[10],"updateEnabled":false}'),
		'Create contact without allowing overwrite'
	);

	do_unmock(@mocks);
}

# Add and remove selected list memberships.
{
	my @mocks = do_mock("abcdef1234", "10", "204", "No Content", "");

	is(update_brevo_contact('abc@example.com', [20], [10]), {status => "ok"}, 'Update selected memberships');

	is($request_method, "PUT", 'Update contact using PUT');

	is(
		decode_json($request_content),
		{listIds => [20], unlinkListIds => [10]},
		'Update only requested list memberships'
	);

	do_unmock(@mocks);
}

# Provider errors and invalid responses.
my @contact_error_cases = (
	{
		desc => 'Missing contact',
		code => 404,
		body => '{}',
		status => "not_found",
	},
	{
		desc => 'Rate limiting',
		code => 429,
		body => '{}',
		status => "rate_limited",
	},
	{
		desc => 'Provider unavailable',
		code => 500,
		body => '{}',
		status => "unavailable",
	},
	{
		desc => 'Malformed JSON',
		code => 200,
		body => 'invalid JSON',
		status => "invalid_response",
	},
	{
		desc => 'Invalid list memberships',
		code => 200,
		body => '{"listIds":null,"emailBlacklisted":false}',
		status => "invalid_response",
	},
	{
		desc => 'Invalid list identifier',
		code => 200,
		body => '{"listIds":["invalid"],"emailBlacklisted":false}',
		status => "invalid_response",
	},
);

foreach my $case_ref (@contact_error_cases) {

	my @mocks = do_mock("abcdef1234", "10", $case_ref->{code}, "", $case_ref->{body});

	is(get_brevo_contact('abc@example.com'), {status => $case_ref->{status}}, $case_ref->{desc});

	do_unmock(@mocks);
}

# Avoid unnecessary requests.
{
	my @mocks = do_mock(undef, "10", "200", "OK", '{}');

	is(get_brevo_contact('abc@example.com'), {status => "not_configured"}, 'Missing Brevo API key');

	is($request_method, undef, 'No request without API key');

	is(update_brevo_contact('abc@example.com', [], []), {status => "ok"}, 'Empty update succeeds without request');

	is($request_method, undef, 'No request for empty update');

	do_unmock(@mocks);
}

{
	my $json_body;

	my $mocked_brevo = mock 'ProductOpener::Brevo' => (
		override => [
			'get_brevo_api_key' => sub {
				return "abcdef1234";
			},
		],
	);

	my $mocked_ua = mock 'LWP::UserAgent' => (
		override => [
			'request' => sub {
				my ($self, $request) = @_;
				$json_body = $request->content;
				return HTTP::Response->new($request->method eq "POST" ? 201 : 204);
			},
		],
	);

	my $result = ProductOpener::Brevo::create_brevo_contact('abc@example.com', ["4"]);

	is($result->{status}, "ok", "Contact creation succeeds");
	like($json_body, qr/"listIds"\s*:\s*\[4\]/, "Contact creation sends numeric list IDs");

	$result = ProductOpener::Brevo::update_brevo_contact('abc@example.com', ["4"], ["5"]);

	is($result->{status}, "ok", "Contact update succeeds");
	like($json_body, qr/"listIds"\s*:\s*\[4\]/, "Contact update sends numeric list IDs");
	like($json_body, qr/"unlinkListIds"\s*:\s*\[5\]/, "Contact update sends numeric unlink list IDs");
}

done_testing();
