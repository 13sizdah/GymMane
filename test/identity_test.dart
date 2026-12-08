import 'package:flutter_test/flutter_test.dart';
import 'package:gymmane/models/profile.dart';
import 'package:gymmane/services/local_store.dart';
import 'package:gymmane/state/fit_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the server identity replaces the default name and empty handle', () async {
    SharedPreferences.setMockInitialValues({});
    await Store.instance.init();
    fit.profile.name = kDefaultName;
    fit.profile.handle = '';
    fit.adoptServerIdentity(name: 'دانیال', id: 'danial_77');
    expect(fit.profile.name, 'دانیال');
    expect(fit.profile.handle, 'danial_77');
  });

  test('a name the user chose is not overwritten', () async {
    SharedPreferences.setMockInitialValues({});
    await Store.instance.init();
    fit.profile.name = 'My Name';
    fit.profile.handle = 'mine';
    fit.adoptServerIdentity(name: 'Server Name', id: 'server_id');
    expect(fit.profile.name, 'My Name');
    expect(fit.profile.handle, 'mine');
  });
}
