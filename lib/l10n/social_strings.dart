import 'l10n.dart';

class SocialText {
  const SocialText();

  bool get _fa => appLanguage == 'fa';

  String get title => _fa ? 'فید فعالیت' : 'Activity feed';
  String get subtitle => _fa ? 'تمرین‌ها و رکوردهای کاربران این سرور' : 'Workouts and records from this server';
  String get composeHint => _fa ? 'چه خبر؟ تمرین امروز چطور بود؟' : 'What is new? How was today?';
  String get publish => _fa ? 'انتشار' : 'Post';
  String get people => _fa ? 'کاربران' : 'People';
  String get follow => _fa ? 'دنبال‌کردن' : 'Follow';
  String get following => _fa ? 'دنبال می‌کنی' : 'Following';
  String get unfollow => _fa ? 'لغو دنبال‌کردن' : 'Unfollow';
  String get empty => _fa ? 'هنوز پستی نیست؛ اولین نفر باش.' : 'No posts yet. Be the first.';
  String get failed => _fa ? 'بارگذاری نشد؛ دوباره تلاش کن.' : 'Could not load. Try again.';
  String get attachLast => _fa ? 'آخرین تمرین را ضمیمه کن' : 'Attach the last workout';
  String get attached => _fa ? 'آخرین تمرین ضمیمه شد' : 'Last workout attached';
  String get visibility => _fa ? 'چه کسی ببیند؟' : 'Who can see it?';
  String get visServer => _fa ? 'همهٔ کاربران سرور' : 'Everybody on the server';
  String get visFollowers => _fa ? 'دنبال‌کننده‌ها' : 'Followers';
  String get visPrivate => _fa ? 'فقط خودم' : 'Only me';
  String get delete => _fa ? 'حذف' : 'Delete';
  String get deleteConfirm => _fa ? 'این پست حذف شود؟' : 'Delete this post?';
  String get noPeople => _fa ? 'کاربر دیگری نیست.' : 'No other users yet.';
  String get workout => _fa ? 'تمرین' : 'Workout';
  String get sets => _fa ? 'ست' : 'sets';
  String get minutesUnit => _fa ? 'دقیقه' : 'min';
  String get retry => _fa ? 'تلاش دوباره' : 'Retry';
  String get close => _fa ? 'بستن' : 'Close';
  String get justNow => _fa ? 'همین حالا' : 'just now';
  String get minutes => _fa ? 'دقیقه پیش' : 'min ago';
  String get hours => _fa ? 'ساعت پیش' : 'h ago';
  String get days => _fa ? 'روز پیش' : 'd ago';
}
