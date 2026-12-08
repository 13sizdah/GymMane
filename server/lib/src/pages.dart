import 'dart:convert';

import 'config.dart';

String _esc(String s) => const HtmlEscape().convert(s);

String personalPage(String html, Person person) => html
    .replaceFirst(RegExp(r'<base href="[^"]*"\s*/?>'),
        '<base href="/${person.name}/">\n  <meta name="gymmane-person" content="${person.name}">')
    .replaceFirst('<title>Gym+</title>', '<title>Gym+ · ${_esc(person.display)}</title>');

String personalManifest(String text, Person person) {
  try {
    final m = jsonDecode(text) as Map<String, dynamic>;
    final label = person.display;
    m['name'] = 'Gym+ · $label';
    m['short_name'] = label.length <= 12 ? label : 'Gym+';
    m['id'] = '/${person.name}/';
    return jsonEncode(m);
  } catch (_) {
    return text;
  }
}

const _style = '''
@font-face { font-family: "Nunito"; font-weight: 800; font-display: swap; src: url("/assets/assets/fonts/Nunito-ExtraBold.ttf") format("truetype"); }
@font-face { font-family: "Nunito"; font-weight: 600; font-display: swap; src: url("/assets/assets/fonts/Nunito-SemiBold.ttf") format("truetype"); }
* { box-sizing: border-box; }
html, body { margin: 0; min-height: 100%; background: #0A0A0A; color: #F2EEE9; }
body { display: flex; align-items: center; justify-content: center; min-height: 100vh; padding: 32px 16px;
  font-family: "Nunito", -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
main { width: 100%; max-width: 360px; display: flex; flex-direction: column; align-items: center; }
.icon { width: 72px; height: 72px; border-radius: 16px; }
h1 { margin: 22px 0 6px; max-width: 100%; font-size: 28px; font-weight: 800; letter-spacing: -.02em; text-align: center;
  overflow-wrap: anywhere; }
p { margin: 0 0 22px; color: #8C857F; font-size: 14px; font-weight: 600; text-align: center; }
nav, form { width: 100%; display: flex; flex-direction: column; gap: 8px; }
.row { display: flex; align-items: center; gap: 12px; min-height: 56px; padding: 10px 16px 10px 10px;
  border-radius: 16px; background: #161514; color: inherit; text-decoration: none; transition: background .15s ease; }
.row:hover, .row:focus-visible { background: #1F1D1B; outline: none; }
.row:active { background: #262321; }
.dot { flex: none; width: 36px; height: 36px; border-radius: 50%; display: grid; place-items: center;
  background: #241F1C; color: #D9A184; font-size: 16px; font-weight: 800; }
.name { flex: 1; min-width: 0; font-size: 17px; font-weight: 800; letter-spacing: -.01em;
  overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.row svg { flex: none; width: 16px; height: 16px; color: #8C857F; }
input { width: 100%; height: 52px; padding: 0 16px; border-radius: 16px; border: 1.5px solid transparent;
  background: #161514; color: #F2EEE9; font: inherit; font-size: 16px; font-weight: 600; outline: none;
  transition: border-color .15s ease; }
input::placeholder { color: #5E5853; }
input:focus { border-color: #D9A184; }
.bad input { border-color: #D97A6C; }
.err { display: none; margin: 2px 4px 0; color: #D97A6C; font-size: 13px; font-weight: 600; }
.bad .err { display: block; }
button { height: 52px; margin-top: 8px; border: 0; border-radius: 999px; background: #F2EEE9; color: #0A0A0A;
  font: inherit; font-size: 16px; font-weight: 800; cursor: pointer; transition: transform .1s ease, opacity .15s ease; }
button:active { transform: scale(.98); opacity: .9; }
button.link { margin: 0; height: auto; padding: 6px 2px; background: none; color: #8C857F; font-size: 14px;
  font-weight: 600; text-decoration: underline; text-underline-offset: 3px; }
button.link:hover { color: #F2EEE9; }
.note { margin: 0 0 18px; color: #D9A184; font-size: 14px; font-weight: 600; text-align: center; }
.again { display: flex; flex-direction: column; align-items: center; }
.back { margin-top: 22px; color: #8C857F; font-size: 14px; font-weight: 600; text-decoration: none; }
.back:hover { color: #F2EEE9; }
.hide { position: absolute; width: 1px; height: 1px; opacity: 0; pointer-events: none; }
''';

String _page(String body, String script, {String lang = 'en'}) => '''<!DOCTYPE html>
<html lang="$lang"${lang == 'fa' ? ' dir="rtl"' : ''}>
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#0A0A0A">
<meta name="color-scheme" content="dark">
<link rel="icon" type="image/png" href="/favicon.png">
<title>Gym+</title>
<style>$_style</style>
</head>
<body>
<main>
<img class="icon" src="/icons/Icon-192.png" alt="">
$body
</main>
<script>
var es = (navigator.language || '').toLowerCase().indexOf('es') === 0;
function say(id, en, sp) { var e = document.getElementById(id); if (e) e[e.tagName === 'INPUT' ? 'placeholder' : 'textContent'] = es ? sp : en; }
if (es) document.documentElement.lang = 'es';
$script
</script>
</body>
</html>''';

const _strings = {
  'en': {
    'who': "Who's training?",
    'whoHint': 'Each person has their own data.',
    'signup': 'Sign up with your phone',
    'passwordHint': 'Enter your password to continue.',
    'password': 'Password',
    'signin': 'Sign in',
    'notYou': 'Not you?',
    'phoneSignin': 'Sign in with an SMS code',
    'signupTitle': 'Create your space',
    'signupHint': 'Enter your mobile number and we will text you a code.',
    'phonePlaceholder': '09123456789',
    'namePlaceholder': 'Name (required)',
    'usernamePlaceholder': 'Username (english, optional)',
    'sendCode': 'Send the code',
    'back': 'Back',
    'codeTitle': 'Enter the code',
    'codeHint': 'We sent a 6-digit code to {phone}.',
    'codePlaceholder': '123456',
    'enter': 'Continue',
    'resend': 'Send the code again',
    'sendFailed': 'The text could not be sent. Try again in a moment.',
    'invalidPhone': 'That mobile number is not valid.',
    'wait': 'We just sent a code. Wait 60 seconds.',
    'busy': 'Too many requests. Try again a bit later.',
    'badCode': 'That code is not right.',
    'expired': 'The code expired. Ask for a new one.',
    'attempts': 'Too many tries. Ask for a new code.',
    'closed': 'Sign up is closed right now.',
    'disabled': 'This account is disabled.',
    'pendingError': 'Your sign-up is waiting for the admin to approve it.',
    'inviteWrong': 'That invite code is not right.',
    'prefixWrong': 'This phone number cannot sign up.',
    'nameWrong': 'Write your name so we can set your ID.',
    'usernameWrong': 'That username is not valid or is taken.',
    'invitePlaceholder': 'Invite code',
    'pendingTitle': 'Waiting for approval',
    'pendingHint': 'Your account was created. The admin will approve it soon.',
    'maintenanceTitle': 'Back in a moment',
    'maintenanceHint': 'Gym+ is being updated. Try again shortly.',
    'wrongWait': 'Too many tries. Wait a few minutes and try again.',
    'wrongPassword': "That password isn't right.",
  },
  'fa': {
    'who': 'چه کسی تمرین می‌کند؟',
    'whoHint': 'هر نفر داده‌های خودش را دارد.',
    'signup': 'ثبت‌نام با شماره موبایل',
    'passwordHint': 'برای ادامه رمزت را وارد کن.',
    'password': 'رمز',
    'signin': 'ورود',
    'notYou': 'تو نیستی؟',
    'phoneSignin': 'ورود با کد پیامکی',
    'signupTitle': 'ساخت فضای شخصی',
    'signupHint': 'شماره موبایلت را وارد کن تا کد ورود برایت پیامک شود.',
    'phonePlaceholder': '۰۹۱۲۳۴۵۶۷۸۹',
    'namePlaceholder': 'نام (الزامی)',
    'usernamePlaceholder': 'آیدی انگلیسی (اختیاری)',
    'sendCode': 'ارسال کد',
    'back': 'بازگشت',
    'codeTitle': 'کد پیامکی',
    'codeHint': 'کد ۶ رقمی به {phone} فرستادیم؛ اینجا وارد کن.',
    'codePlaceholder': '۱۲۳۴۵۶',
    'enter': 'ادامه',
    'resend': 'ارسال دوبارهٔ کد',
    'sendFailed': 'ارسال پیامک انجام نشد. کمی بعد دوباره تلاش کن.',
    'invalidPhone': 'شماره موبایل معتبر نیست.',
    'wait': 'همین حالا کد فرستادیم؛ ۶۰ ثانیه صبر کن.',
    'busy': 'درخواست زیاد است؛ کمی بعد دوباره تلاش کن.',
    'badCode': 'کد درست نیست.',
    'expired': 'کد منقضی شده؛ کد تازه بگیر.',
    'attempts': 'تلاش زیاد؛ کد تازه بگیر.',
    'closed': 'ثبت‌نام فعلاً بسته است.',
    'disabled': 'این حساب غیرفعال شده است.',
    'pendingError': 'ثبت‌نامت در انتظار تأیید مدیر است.',
    'inviteWrong': 'کد دعوت درست نیست.',
    'prefixWrong': 'این شماره اجازهٔ ثبت‌نام ندارد.',
    'nameWrong': 'نامت را بنویس تا شناسه‌ات ساخته شود.',
    'usernameWrong': 'این آیدی معتبر یا آزاد نیست.',
    'invitePlaceholder': 'کد دعوت',
    'pendingTitle': 'در انتظار تأیید',
    'pendingHint': 'حسابت ساخته شد. مدیر به‌زودی تأییدش می‌کند.',
    'maintenanceTitle': 'چند لحظه صبر کن',
    'maintenanceHint': 'Gym+ در حال به‌روزرسانی است. کمی بعد دوباره سر بزن.',
    'wrongWait': 'تلاش زیاد. چند دقیقه صبر کن و دوباره امتحان کن.',
    'wrongPassword': 'رمز درست نیست.',
  },
};

Map<String, String> _stringsFor(String lang) => _strings[lang] ?? _strings['en']!;

String signupErrorText(String lang, String id) {
  final s = _stringsFor(lang);
  final key = switch (id) {
    'phone' => 'invalidPhone',
    'wait' => 'wait',
    'busy' => 'busy',
    'send' => 'sendFailed',
    'code' => 'badCode',
    'expired' => 'expired',
    'attempts' => 'attempts',
    'disabled' => 'disabled',
    'pending' => 'pendingError',
    'invite' => 'inviteWrong',
    'prefix' => 'prefixWrong',
    'name' => 'nameWrong',
    'username' => 'usernameWrong',
    _ => 'closed',
  };
  return s[key]!;
}

String announcementBanner(String text) =>
    text.trim().isEmpty ? '' : '<p class="note">${_esc(text)}</p>';

String pickerPage(List<Person> people, {bool signup = false, String lang = 'en', String announcement = ''}) {
  final s = _stringsFor(lang);
  final rows = StringBuffer();
  for (final p in people) {
    final label = _esc(p.display);
    rows.write('<a class="row" href="/${p.name}/"><span class="dot">${_esc(p.display.substring(0, 1).toUpperCase())}</span>'
        '<span class="name">$label</span>'
        '<svg viewBox="0 0 256 256" aria-hidden="true"><path d="M96 48l80 80-80 80" fill="none" '
        'stroke="currentColor" stroke-width="20" stroke-linecap="round" stroke-linejoin="round"/></svg></a>');
  }
  if (signup) {
    rows.write('<a class="row" href="/signup"><span class="dot">+</span>'
        '<span class="name">${_esc(s['signup']!)}</span>'
        '<svg viewBox="0 0 256 256" aria-hidden="true"><path d="M96 48l80 80-80 80" fill="none" '
        'stroke="currentColor" stroke-width="20" stroke-linecap="round" stroke-linejoin="round"/></svg></a>');
  }
  final script = lang == 'es'
      ? "say('t', \"Who's training?\", '¿Quién entrena?');\nsay('s', 'Each person has their own data.', 'Cada persona tiene sus propios datos.');"
      : '';
  return _page(
    '${announcementBanner(announcement)}<h1 id="t">${_esc(s['who']!)}</h1>\n<p id="s">${_esc(s['whoHint']!)}</p>\n<nav>$rows</nav>',
    script,
    lang: lang,
  );
}

String loginPage({
  required String action,
  Person? person,
  bool wrong = false,
  bool wait = false,
  bool shared = false,
  bool signup = false,
  String? phone,
  String lang = 'en',
  String announcement = '',
}) {
  final s = _stringsFor(lang);
  final title = person == null ? 'Gym+' : _esc(person.display);
  final user = person?.name ?? 'gymmane';
  final links = StringBuffer();
  if (phone != null) {
    links.write('<a class="back" href="/signup?phone=${Uri.encodeComponent(phone)}">${_esc(s['phoneSignin']!)}</a>');
  } else if (signup) {
    links.write('<a class="back" href="/signup">${_esc(s['signup']!)}</a>');
  }
  if (shared) links.write('<a class="back" href="/">${_esc(s['notYou']!)}</a>');
  final script = lang == 'es'
      ? "say('s', 'Enter your password to continue.', 'Escribe tu contraseña para entrar.');\n"
          "say('p', 'Password', 'Contraseña');\n"
          "if (document.querySelector('form[data-wait]')) say('e', 'Too many tries. Wait a few minutes and try again.', 'Demasiados intentos. Espera unos minutos y vuelve a probar.');\n"
          "else say('e', \"That password isn't right.\", 'Esa contraseña no es correcta.');\n"
          "say('go', 'Sign in', 'Entrar');\n"
          "say('b', 'Not you?', '¿No eres tú?');"
      : '';
  return _page(
    '${announcementBanner(announcement)}<h1>$title</h1>\n<p id="s">${_esc(s['passwordHint']!)}</p>\n'
        '<form method="post" action="$action"${wrong || wait ? ' class="bad"' : ''}${wait ? ' data-wait="1"' : ''}>'
        '<input class="hide" type="text" name="username" value="$user" autocomplete="username" tabindex="-1" aria-hidden="true">'
        '<input id="p" type="password" name="password" placeholder="${_esc(s['password']!)}" autocomplete="current-password" autofocus required>'
        '<div class="err" id="e" role="alert">${_esc(wait ? s['wrongWait']! : s['wrongPassword']!)}</div>'
        '<button id="go" type="submit">${_esc(s['signin']!)}</button></form>$links',
    script,
    lang: lang,
  );
}

String signupPhonePage({
  required String lang,
  String? error,
  String? phone,
  String? name,
  String? username,
  String? invite,
  bool inviteRequired = false,
  bool closed = false,
  String announcement = '',
}) {
  final s = _stringsFor(lang);
  final body = StringBuffer()
    ..write(announcementBanner(announcement))
    ..write('<h1>${_esc(s['signupTitle']!)}</h1>\n<p>${_esc(s['signupHint']!)}</p>\n');
  if (closed) {
    body.write('<p class="note">${_esc(s['closed']!)}</p>');
  } else {
    body.write('<form method="post" action="/signup/request"${error != null ? ' class="bad"' : ''}>'
        '<input id="p" type="tel" name="phone" value="${_esc(phone ?? '')}" '
        'placeholder="${_esc(s['phonePlaceholder']!)}" inputmode="numeric" autocomplete="tel" autofocus required>'
        '<input id="n" type="text" name="name" value="${_esc(name ?? '')}" '
        'placeholder="${_esc(s['namePlaceholder']!)}" autocomplete="name" maxlength="40" required>'
        '<input id="u" type="text" name="username" value="${_esc(username ?? '')}" '
        'placeholder="${_esc(s['usernamePlaceholder']!)}" autocomplete="username" maxlength="24" '
        'pattern="[a-z0-9_]{3,24}">'
        '${inviteRequired ? '<input id="i" type="text" name="invite" value="${_esc(invite ?? '')}" placeholder="${_esc(s['invitePlaceholder']!)}" autocomplete="off">' : ''}'
        '<div class="err" role="alert">${_esc(error ?? '')}</div>'
        '<button type="submit">${_esc(s['sendCode']!)}</button></form>');
  }
  body.write('<a class="back" href="/">${_esc(s['back']!)}</a>');
  return _page(body.toString(), '', lang: lang);
}

String signupCodePage({
  required String lang,
  required String phone,
  String name = '',
  String username = '',
  String? error,
  bool wait = false,
}) {
  final s = _stringsFor(lang);
  final masked = _esc(maskPhone(phone));
  final hint = s['codeHint']!.replaceAll('{phone}', masked);
  return _page(
    '<h1>${_esc(s['codeTitle']!)}</h1>\n<p>$hint</p>\n'
        '<form method="post" action="/signup/verify"${error != null ? ' class="bad"' : ''}>'
        '<input class="hide" type="text" name="phone" value="${_esc(phone)}">'
        '<input class="hide" type="text" name="name" value="${_esc(name)}">'
        '<input id="c" type="text" name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" '
        'pattern="[0-9]{6}" placeholder="${_esc(s['codePlaceholder']!)}" autofocus required>'
        '<div class="err" role="alert">${_esc(error ?? '')}</div>'
        '<button type="submit">${_esc(s['enter']!)}</button></form>'
        '<form class="again" method="post" action="/signup/resend"${wait ? ' data-wait="1"' : ''}>'
        '<input class="hide" type="text" name="phone" value="${_esc(phone)}">'
        '<button class="link" type="submit">${_esc(s['resend']!)}</button></form>'
        '<a class="back" href="/">${_esc(s['back']!)}</a>',
    '',
    lang: lang,
  );
}

String maskPhone(String phone) {
  if (phone.length < 8) return '***';
  return '${phone.substring(0, 4)}***${phone.substring(phone.length - 4)}';
}

String disabledPage({String lang = 'fa'}) => _page(
      lang == 'fa'
          ? '<h1>حساب غیرفعال است</h1><p>دسترسی این حساب را مدیر بسته است.</p>'
          : '<h1>Account disabled</h1><p>The administrator closed this account.</p>',
      '',
      lang: lang,
    );

String pendingPage({String lang = 'fa'}) {
  final s = _stringsFor(lang);
  return _page(
    '<h1>${_esc(s['pendingTitle']!)}</h1><p>${_esc(s['pendingHint']!)}</p>',
    '',
    lang: lang,
  );
}

String maintenancePage({String lang = 'fa'}) {
  final s = _stringsFor(lang);
  return _page(
    '<h1>${_esc(s['maintenanceTitle']!)}</h1><p>${_esc(s['maintenanceHint']!)}</p>',
    '',
    lang: lang,
  );
}
