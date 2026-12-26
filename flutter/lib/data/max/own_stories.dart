/// Only validated, own-account archive metadata leaves the protocol layer.
/// Reading this list does not fetch media, mark stories as seen or publish.
typedef OwnStory = ({int id, int time, bool video, int views, int reactions});

typedef OwnStoriesPage = ({List<OwnStory> stories, int? marker});

OwnStoriesPage decodeOwnStories(Object? data, int owner) {
  const invalid = FormatException('Invalid story archive');
  if (owner <= 0 ||
      data is! Map ||
      data['stories'] is! List ||
      data['success'] == false ||
      data['ok'] == false ||
      data['error'] != null ||
      data['errorCode'] != null) {
    throw invalid;
  }
  final marker = data['marker'];
  if (data.containsKey('marker') && (marker is! int || marker < 0)) {
    throw invalid;
  }
  bool int32(Object? value) =>
      value is int && value >= -2147483648 && value <= 2147483647;
  final stories = <OwnStory>[];
  for (final row in data['stories'] as List) {
    if (row is! Map ||
        row['id'] is! int ||
        row['time'] is! int ||
        row['updateTime'] is! int ||
        !int32(row['settings']) ||
        !int32(row['expiration']) ||
        !int32(row['viewsCount']) ||
        !int32(row['reactionsCount']) ||
        (row.containsKey('cid') && row['cid'] is! int) ||
        (row.containsKey('version') && !int32(row['version']))) {
      throw invalid;
    }
    final source = row['owner'];
    final media = row['media'];
    if (source is! Map ||
        source['type'] is! int ||
        source['type'] != 0 ||
        source['ownerId'] is! int ||
        source['ownerId'] != owner ||
        media is! Map ||
        !const {'PHOTO', 'VIDEO'}.contains(media['_type'])) {
      throw invalid;
    }
    final layers = row['layers'];
    final reaction = row['reaction'];
    if (row.containsKey('layers') &&
        (layers is! List || layers.any((layer) => layer is! Map))) {
      throw invalid;
    }
    if (row.containsKey('reaction') &&
        (reaction is! Map ||
            reaction['id'] is! String ||
            reaction['reactionType'] is! int ||
            !const {0, 1}.contains(reaction['reactionType']))) {
      throw invalid;
    }
    stories.add((
      id: row['id'] as int,
      time: row['time'] as int,
      video: media['_type'] == 'VIDEO',
      views: row['viewsCount'] as int,
      reactions: row['reactionsCount'] as int,
    ));
  }
  return (
    stories: List<OwnStory>.unmodifiable(stories),
    marker: marker is int && marker > 0 ? marker : null,
  );
}
