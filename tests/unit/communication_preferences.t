use ProductOpener::PerlStandards;

use Test2::V0;
use JSON::MaybeXS qw(decode_json);
use ProductOpener::CommunicationPreferences
	qw/validate_communication_preferences_patch build_communication_topic_registry get_communication_topic_registry/;
use ProductOpener::CommunicationPreferences qw(
	get_communication_preferences
	update_communication_preferences
);
use JSON ();

my $configured_topics_ref = {
	newsletter => 1,
	donations => 1,
	api_updates => 1,
};

my @cases = (
	['{"topics":{"newsletter":true}}', undef],
	['{"topics":{"newsletter":false}}', undef],
	['{"topics":{"newsletter":true,"donations":false}}', undef],
	['{"topics":{"newsletter":1}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":0}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":"true"}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":null}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":[]}}', "invalid_type_must_be_boolean"],
	['{"topics":{"unknown":true}}', "unknown_communication_topic"],
	['{"topics":[]}', "invalid_type_must_be_object"],
	['{"topics":null}', "invalid_type_must_be_object"],
	['{"topics":{}}', "empty_preferences_update"],
	['{}', "empty_preferences_update"],
	['[]', "invalid_type_must_be_object"],
	['{"email":"another@example.com"}', "unknown_communication_preference"],
	['{"unsubscribe_all":true}', undef],
	['{"unsubscribe_all":false}', "invalid_unsubscribe_all"],
	['{"unsubscribe_all":1}', "invalid_unsubscribe_all"],
	['{"unsubscribe_all":true,"topics":{"newsletter":true}}', "conflicting_preferences_update"],
);

foreach my $case_ref (@cases) {
	my ($json, $expected_error) = @{$case_ref};

	my $patch_ref = decode_json($json);
	my $error_ref = validate_communication_preferences_patch($patch_ref, $configured_topics_ref);

	is(defined $error_ref ? $error_ref->{id} : undef, $expected_error, $json);
}

my $patch_ref = decode_json('{"topics":{"newsletter":false}}');

validate_communication_preferences_patch($patch_ref, $configured_topics_ref);

is($patch_ref, decode_json('{"topics":{"newsletter":false}}'), 'Validation preserves the original partial update');

my @registry_cases = (
	{
		desc => 'No topics configured',
		expected => {},
	},
	{
		desc => 'Preserve legacy newsletter configuration',
		newsletter => 123,
		expected => {newsletter => 123},
	},
	{
		desc => 'Additional communication topic',
		newsletter => 123,
		additional => '{"donations":456}',
		expected => {newsletter => 123, donations => 456},
	},
	{
		desc => 'Newsletter cannot be overridden',
		newsletter => 123,
		additional => '{"newsletter":456}',
	},
	{
		desc => 'Duplicate list mapping',
		newsletter => 123,
		additional => '{"donations":123}',
	},
	{
		desc => 'Invalid list ID',
		additional => '{"donations":0}',
	},
	{
		desc => 'Invalid boolean list ID',
		additional => '{"donations":true}',
	},
	{
		desc => 'Invalid topic identifier',
		additional => '{"invalid-topic":456}',
	},
	{
		desc => 'Malformed JSON configuration',
		additional => 'invalid json',
	},
	{
		desc => 'Non-object configuration',
		additional => '[]',
	},
);

foreach my $case_ref (@registry_cases) {

	my ($registry_ref, $error) = build_communication_topic_registry($case_ref->{newsletter}, $case_ref->{additional});

	is($registry_ref, $case_ref->{expected}, $case_ref->{desc});

	is(
		$error,
		defined $case_ref->{expected} ? undef : "invalid_topic_configuration",
		"$case_ref->{desc} - error status"
	);
}

{
	local $ProductOpener::Config2::list_id = 123;
	local $ProductOpener::Config2::communication_topic_list_ids = '{"api_updates":456}';

	my ($registry_ref, $error) = get_communication_topic_registry();

	is($registry_ref, {newsletter => 123, api_updates => 456}, 'Read deployment configuration');
	is($error, undef, 'Valid deployment configuration');
}

# Build a mocked Brevo contact response.
sub brevo_contact_result ($list_ids_ref, $unsubscribed_ref = [], $blocked = 0) {

	return {
		status => "ok",
		contact => {
			listIds => $list_ids_ref,
			listUnsubscribed => $unsubscribed_ref,
			emailBlacklisted => $blocked ? JSON::true : JSON::false,
		},
	};
}

my @synchronization_cases = (
	{
		desc => 'Read existing preferences',
		reads => [brevo_contact_result([10, 99])],
		writes => [],
		status => "ok",
		topics => '{"newsletter":true,"donations":false}',
	},
	{
		desc => 'Read missing contact',
		reads => [{status => "not_found"}],
		writes => [],
		status => "ok",
		topics => '{"newsletter":false,"donations":false}',
	},
	{
		desc => 'Read globally blocked contact',
		reads => [brevo_contact_result([10, 20], [], 1)],
		writes => [],
		status => "ok",
		topics => '{"newsletter":false,"donations":false}',
	},
	{
		desc => 'Read unsubscribed list membership',
		reads => [brevo_contact_result([10, 20], [10])],
		writes => [],
		status => "ok",
		topics => '{"newsletter":false,"donations":true}',
	},
	{
		desc => 'Update selected topics',
		patch => '{"topics":{"newsletter":false,"donations":true}}',
		reads => [brevo_contact_result([10, 99]), brevo_contact_result([20, 99]),],
		writes => [["update", [20], [10]]],
		status => "ok",
		topics => '{"newsletter":false,"donations":true}',
	},
	{
		desc => 'Unsubscribe from configured topics',
		patch => '{"unsubscribe_all":true}',
		reads => [brevo_contact_result([10, 20, 99]), brevo_contact_result([99]),],
		writes => [["update", [], [20, 10]]],
		status => "ok",
		topics => '{"newsletter":false,"donations":false}',
	},
	{
		desc => 'Create missing contact when subscribing',
		patch => '{"topics":{"newsletter":true}}',
		reads => [{status => "not_found"}, brevo_contact_result([10]),],
		writes => [["create", [10]]],
		status => "ok",
		topics => '{"newsletter":true,"donations":false}',
	},
	{
		desc => 'Do not create contact when unsubscribing',
		patch => '{"topics":{"newsletter":false}}',
		reads => [{status => "not_found"}],
		writes => [],
		status => "ok",
		topics => '{"newsletter":false,"donations":false}',
	},
	{
		desc => 'Already subscribed',
		patch => '{"topics":{"newsletter":true}}',
		reads => [brevo_contact_result([10])],
		writes => [],
		status => "ok",
		topics => '{"newsletter":true,"donations":false}',
	},
	{
		desc => 'Preserve global email suppression',
		patch => '{"topics":{"newsletter":true}}',
		reads => [brevo_contact_result([], [], 1)],
		writes => [],
		status => "subscription_blocked",
	},
	{
		desc => 'Preserve list unsubscribe',
		patch => '{"topics":{"newsletter":true}}',
		reads => [brevo_contact_result([10], [10])],
		writes => [],
		status => "subscription_blocked",
	},
	{
		desc => 'Remove membership even when globally blocked',
		patch => '{"topics":{"newsletter":false}}',
		reads => [brevo_contact_result([10], [], 1), brevo_contact_result([], [], 1),],
		writes => [["update", [], [10]]],
		status => "ok",
		topics => '{"newsletter":false,"donations":false}',
	},
	{
		desc => 'Reject invalid patch before contacting Brevo',
		patch => '{"topics":{"newsletter":1}}',
		reads => [],
		writes => [],
		status => "invalid_patch",
	},
	{
		desc => 'Provider read failure',
		reads => [{status => "unavailable"}],
		writes => [],
		status => "unavailable",
	},
	{
		desc => 'Provider update failure',
		patch => '{"topics":{"newsletter":true}}',
		reads => [brevo_contact_result([])],
		writes => [["update", [10], []]],
		write_status => "unavailable",
		status => "unavailable",
	},
	{
		desc => 'Provider does not confirm update',
		patch => '{"topics":{"newsletter":true}}',
		reads => [brevo_contact_result([]), brevo_contact_result([]),],
		writes => [["update", [10], []]],
		status => "update_not_confirmed",
	},
);

foreach my $case_ref (@synchronization_cases) {

	subtest $case_ref->{desc} => sub {

		my @reads = @{$case_ref->{reads}};
		my @writes;

		my $mocked_preferences = mock 'ProductOpener::CommunicationPreferences' => (
			override => [
				get_communication_topic_registry => sub {
					return ({newsletter => 10, donations => 20}, undef);
				},
			],
		);

		my $mocked_brevo = mock 'ProductOpener::Brevo' => (
			override => [
				get_brevo_contact => sub {
					return shift(@reads) // {status => "unexpected_request"};
				},
				create_brevo_contact => sub ($email, $list_ids_ref) {
					push @writes, ["create", $list_ids_ref];
					return {status => $case_ref->{write_status} // "ok"};
				},
				update_brevo_contact => sub ($email, $add_ref, $remove_ref) {
					push @writes, ["update", $add_ref, $remove_ref];
					return {status => $case_ref->{write_status} // "ok"};
				},
			],
		);

		my $result_ref;

		if (exists $case_ref->{patch}) {
			$result_ref = update_communication_preferences('abc@example.com', decode_json($case_ref->{patch}),);
		}
		else {
			$result_ref = get_communication_preferences('abc@example.com');
		}

		is($result_ref->{status}, $case_ref->{status}, 'Result status');

		is(\@writes, $case_ref->{writes}, 'Expected provider writes');

		is(\@reads, [], 'Expected provider reads completed');

		if (exists $case_ref->{topics}) {
			is(
				$result_ref->{preferences}{topics},
				decode_json($case_ref->{topics}),
				'Expected communication preferences'
			);
		}
	};
}

done_testing();
