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
use JSON::MaybeXS qw(is_bool);

BEGIN {
	use vars qw(@ISA @EXPORT_OK %EXPORT_TAGS);
	@EXPORT_OK = qw(
		&validate_communication_preferences_patch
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

1;
