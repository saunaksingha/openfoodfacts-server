# This file is part of Product Opener.
#
# Product Opener
# Copyright (C) 2011-2026 Association Open Food Facts
# Contact: contact@openfoodfacts.org
# Address: 21 rue des Iles, 94100 Saint-Maur des Fossés, France
#
# Product Opener is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as
# published by the Free Software Foundation, either version 3 of the
# License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

package ProductOpener::CommunicationPreferences;

use ProductOpener::PerlStandards;
use Exporter qw< import >;
use JSON::MaybeXS qw(decode_json is_bool);
use ProductOpener::Config2 ();
use ProductOpener::Brevo ();
use JSON ();

BEGIN {
	use vars qw(@ISA @EXPORT_OK %EXPORT_TAGS);
	@EXPORT_OK = qw(
		&validate_communication_preferences_patch
		&build_communication_topic_registry
		&get_communication_topic_registry
		&get_communication_preferences
		&update_communication_preferences
	);
	%EXPORT_TAGS = (all => [@EXPORT_OK]);
}

use vars @EXPORT_OK;

=head1 NAME

ProductOpener::CommunicationPreferences - Manage user communication preferences

=head2 validate_communication_preferences_patch ($patch_ref, $configured_topics_ref)

Validate a partial communication preferences update against the configured topics.

Returns undef on success, or a validation error hash reference on failure.
Does not modify the supplied preferences.

=cut

sub validate_communication_preferences_patch ($patch_ref, $configured_topics_ref) {

	if (ref($patch_ref) ne 'HASH') {
		return {id => "invalid_type_must_be_object", field => "body"};
	}

	if (not keys %{$patch_ref}) {
		return {id => "empty_preferences_update", field => "body"};
	}

	foreach my $field (sort keys %{$patch_ref}) {
		if (($field ne 'topics') and ($field ne 'unsubscribe_all')) {
			return {id => "unknown_communication_preference", field => "body"};
		}
	}

	if (exists $patch_ref->{unsubscribe_all}) {

		if (scalar(keys %{$patch_ref}) != 1) {
			return {id => "conflicting_preferences_update", field => "unsubscribe_all"};
		}

		if ((not is_bool($patch_ref->{unsubscribe_all})) or (not $patch_ref->{unsubscribe_all})) {
			return {id => "invalid_unsubscribe_all", field => "unsubscribe_all"};
		}

		return;
	}

	my $topics_ref = $patch_ref->{topics};

	if (ref($topics_ref) ne 'HASH') {
		return {id => "invalid_type_must_be_object", field => "topics"};
	}

	if (not keys %{$topics_ref}) {
		return {id => "empty_preferences_update", field => "topics"};
	}

	foreach my $topic (sort keys %{$topics_ref}) {

		if (not exists $configured_topics_ref->{$topic}) {
			return {id => "unknown_communication_topic", field => "topics"};
		}

		if (not is_bool($topics_ref->{$topic})) {
			return {id => "invalid_type_must_be_boolean", field => "topics"};
		}
	}

	return;
}

=head2 build_communication_topic_registry ($newsletter_list_id, $additional_topics_json)

Build the configured topic registry.

Returns ($registry_ref, undef) on success, or (undef, $error_id)
if the configuration is invalid.

=cut

sub build_communication_topic_registry ($newsletter_list_id, $additional_topics_json) {

	my %registry;
	my %used_list_ids;

	if (defined $newsletter_list_id and $newsletter_list_id ne '') {

		if (not is_valid_list_id($newsletter_list_id)) {
			return (undef, "invalid_topic_configuration");
		}

		$registry{newsletter} = 0 + $newsletter_list_id;
		$used_list_ids{$registry{newsletter}} = 1;
	}

	my $additional_topics_ref = {};

	if (defined $additional_topics_json and $additional_topics_json ne '') {
		eval {$additional_topics_ref = decode_json($additional_topics_json);};

		if ($@ or ref($additional_topics_ref) ne 'HASH') {
			return (undef, "invalid_topic_configuration");
		}
	}

	foreach my $topic (sort keys %{$additional_topics_ref}) {

		my $list_id = $additional_topics_ref->{$topic};

		if (   ($topic !~ /\A[a-z][a-z0-9_]{0,63}\z/)
			or ($topic eq 'newsletter')
			or (not is_valid_list_id($list_id)))
		{
			return (undef, "invalid_topic_configuration");
		}

		$list_id = 0 + $list_id;

		if (exists $used_list_ids{$list_id}) {
			return (undef, "invalid_topic_configuration");
		}

		$registry{$topic} = $list_id;
		$used_list_ids{$list_id} = 1;
	}

	return (\%registry, undef);
}

sub is_valid_list_id ($list_id) {

	return (defined $list_id and not ref($list_id) and not is_bool($list_id) and $list_id =~ /\A[1-9][0-9]{0,14}\z/);
}

=head2 get_communication_topic_registry ()

Build the registry from the existing deployment configuration.

=cut

sub get_communication_topic_registry () {

	return build_communication_topic_registry($ProductOpener::Config2::list_id,
		$ProductOpener::Config2::communication_topic_list_ids);
}

# Read the existing contact, treating a missing contact as unsubscribed.
sub _get_communication_contact ($email) {

	my $result_ref = ProductOpener::Brevo::get_brevo_contact($email);

	if ($result_ref->{status} eq "not_found") {
		return {
			status => "ok",
			contact_exists => 0,
			contact => {
				listIds => [],
				listUnsubscribed => [],
				emailBlacklisted => JSON::false,
			},
		};
	}

	if ($result_ref->{status} eq "ok") {
		$result_ref->{contact_exists} = 1;
	}

	return $result_ref;
}

# Convert Brevo list memberships into communication preferences.
sub _preferences_from_contact ($contact_ref, $configured_topics_ref) {

	my %memberships = map {$_ => 1} @{$contact_ref->{listIds}};
	my %unsubscribed = map {$_ => 1} @{$contact_ref->{listUnsubscribed}};

	my %topics;

	foreach my $topic (sort keys %{$configured_topics_ref}) {

		my $list_id = $configured_topics_ref->{$topic};

		my $subscribed
			= $memberships{$list_id}
			&& (not $unsubscribed{$list_id})
			&& (not $contact_ref->{emailBlacklisted});

		$topics{$topic} = $subscribed ? JSON::true : JSON::false;
	}

	return {
		topics => \%topics,
		email_blocklisted => $contact_ref->{emailBlacklisted},
	};
}

=head2 get_communication_preferences ($email)

Retrieve the communication preferences of a user.

=cut

sub get_communication_preferences ($email) {

	my ($configured_topics_ref, $configuration_error) = get_communication_topic_registry();

	if (defined $configuration_error) {
		return {status => "invalid_topic_configuration"};
	}

	if (not keys %{$configured_topics_ref}) {
		return {status => "not_configured"};
	}

	my $result_ref = _get_communication_contact($email);

	if ($result_ref->{status} ne "ok") {
		return $result_ref;
	}

	return {
		status => "ok",
		preferences => _preferences_from_contact($result_ref->{contact}, $configured_topics_ref),
	};
}

=head2 update_communication_preferences ($email, $patch_ref)

Apply a partial update to the user's communication preferences.

Preserve unrelated list memberships and existing email suppression.

=cut

sub update_communication_preferences ($email, $patch_ref) {

	my ($configured_topics_ref, $configuration_error) = get_communication_topic_registry();

	if (defined $configuration_error) {
		return {status => "invalid_topic_configuration"};
	}

	if (not keys %{$configured_topics_ref}) {
		return {status => "not_configured"};
	}

	my $error_ref = validate_communication_preferences_patch($patch_ref, $configured_topics_ref);

	if (defined $error_ref) {
		return {
			status => "invalid_patch",
			error => $error_ref,
		};
	}

	my $result_ref = _get_communication_contact($email);

	if ($result_ref->{status} ne "ok") {
		return $result_ref;
	}

	my $contact_ref = $result_ref->{contact};

	my %memberships = map {$_ => 1} @{$contact_ref->{listIds}};
	my %unsubscribed = map {$_ => 1} @{$contact_ref->{listUnsubscribed}};

	my %requested_topics;

	if (exists $patch_ref->{unsubscribe_all}) {
		%requested_topics = map {$_ => JSON::false} keys %{$configured_topics_ref};
	}
	else {
		%requested_topics = %{$patch_ref->{topics}};
	}

	my @add_list_ids;
	my @remove_list_ids;

	foreach my $topic (sort keys %requested_topics) {

		my $list_id = $configured_topics_ref->{$topic};

		if ($requested_topics{$topic}) {

			if ($contact_ref->{emailBlacklisted} or $unsubscribed{$list_id}) {
				return {
					status => "subscription_blocked",
					topic => $topic,
				};
			}

			if (not $memberships{$list_id}) {
				push @add_list_ids, $list_id;
			}
		}
		elsif ($memberships{$list_id}) {
			push @remove_list_ids, $list_id;
		}
	}

	if (@add_list_ids or @remove_list_ids) {

		my $update_ref;

		if ($result_ref->{contact_exists}) {
			$update_ref = ProductOpener::Brevo::update_brevo_contact($email, \@add_list_ids, \@remove_list_ids);
		}
		else {
			$update_ref = ProductOpener::Brevo::create_brevo_contact($email, \@add_list_ids);
		}

		if ($update_ref->{status} ne "ok") {
			return $update_ref;
		}

		$result_ref = _get_communication_contact($email);

		if ($result_ref->{status} ne "ok") {
			return {status => "update_not_confirmed"};
		}

		$contact_ref = $result_ref->{contact};
	}

	my $preferences_ref = _preferences_from_contact($contact_ref, $configured_topics_ref);

	my %updated_memberships = map {$_ => 1} @{$contact_ref->{listIds}};

	foreach my $topic (sort keys %requested_topics) {

		my $list_id = $configured_topics_ref->{$topic};

		if ($requested_topics{$topic}) {
			if (not $preferences_ref->{topics}{$topic}) {
				return {status => "update_not_confirmed"};
			}
		}
		elsif ($updated_memberships{$list_id}) {
			return {status => "update_not_confirmed"};
		}
	}

	return {
		status => "ok",
		preferences => $preferences_ref,
	};
}

1;
