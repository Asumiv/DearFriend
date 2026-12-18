/// Protected QQ backups/snapshots must not look like old record lists.
/// v2.1 ignores numeric schema versions on restore and reserializes rows
/// without their scope. It rejects this envelope before any data is written.
abstract final class QqWireRecords {
  static const _format = 'qq-member-scope';

  static Object encode(
    Iterable<Map<String, dynamic>> rows, {
    required bool protected,
  }) {
    final records = rows.toList(growable: false);
    return protected ? {'format': _format, 'records': records} : records;
  }

  static List<Map<String, dynamic>> decode(
    Object? wire, {
    required String field,
    bool protected = false,
  }) {
    final records = protected && wire is Map && wire['format'] == _format
        ? wire['records']
        : protected
        ? null
        : wire;
    if (records is! List) throw FormatException('Invalid $field collection');
    return [
      for (final row in records)
        if (row is Map<String, dynamic> &&
            (!protected ||
                !row.containsKey('qqMember') &&
                    !row.containsKey('qqBody') &&
                    !row.containsKey('legacyQqUnsafe') ||
                row['qqBody'] is Map &&
                    (row['qqMember'] is String ||
                        row['legacyQqUnsafe'] == true)))
          row
        else
          throw FormatException('Invalid $field record'),
    ];
  }
}
