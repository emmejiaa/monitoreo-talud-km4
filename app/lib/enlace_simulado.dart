import 'dart:async';
import 'dart:math';

import 'enlace.dart';

// Imita al Arduino (incluidos los comandos): un ciclo de 50 s en el que la
// humedad sube como en una lluvia (normal → amarilla → roja) y luego baja
class EnlaceSimulado implements Enlace {
  EnlaceSimulado() {
    _arranque = Timer(const Duration(milliseconds: 1200), () {
      _estados.add(EstadoEnlace.conectado);
      _lineas.add('Prototipo Km 4 (Arduino UNO) - iniciando');
      _lineas.add('[OK] Linea base inicial establecida');
      _medir();
      _reiniciarBase();
      _envio = Timer.periodic(const Duration(seconds: 1), (_) => _enviarLectura());
    });
  }

  final _lineas = StreamController<String>.broadcast();
  final _estados = StreamController<EstadoEnlace>.broadcast();
  final _azar = Random();
  late final Timer _arranque;
  Timer? _envio;
  int _segundos = 0;

  int _seco = 800, _mojado = 350;
  int _buzHz = 1200, _buzMs = 120;
  final _limites = <String, List<double>>{
    'hum': [15, 25],
    'inc': [2.5, 5],
    'dis': [3, 6],
  };

  int _crudoHum = 557;
  int _baseCrudoHum = 557;
  List<double> _actual = [54, 1.2];
  List<double> _base = [54, 1.2];

  @override
  Stream<String> get lineas => _lineas.stream;
  @override
  Stream<EstadoEnlace> get estados => _estados.stream;
  @override
  String? get motivoFallo => null;

  double _lluvia() {
    final f = _segundos % 50;
    if (f < 10) return 0;
    if (f < 20) return 0.6 * (f - 10) / 10;
    if (f < 30) return 0.6 + 0.4 * (f - 20) / 10;
    if (f < 38) return 1;
    return 1 - (f - 38) / 12;
  }

  double _ruido(double amp) => (_azar.nextDouble() * 2 - 1) * amp;

  double _humedad(int crudo) =>
      (100 * (_seco - crudo) / (_seco - _mojado)).clamp(0, 100).toDouble();

  void _medir() {
    final l = _lluvia();
    final mov = max(0.0, l - 0.6) / 0.4;
    _crudoHum = (557 - 135 * l + _ruido(1.5)).round();
    _actual = [_humedad(_crudoHum), 1.2 + 5.5 * mov + _ruido(0.05)];
  }

  int _nivelPorDelta(double d, String sensor) {
    final [am, ro] = _limites[sensor]!;
    if (d >= ro) return 2;
    if (d >= am) return 1;
    return 0;
  }

  void _enviarLectura() {
    _segundos++;
    _medir();
    final [hum, inc] = _actual;
    final dHum = hum - _humedad(_baseCrudoHum), dInc = inc - _base[1];
    final nivel = max(_nivelPorDelta(dHum, 'hum'), _nivelPorDelta(dInc.abs(), 'inc'));
    String f(double v) => v.toStringAsFixed(2);
    _lineas.add('{"hum":${f(hum)},"inc":${f(inc)},"dis":0.00,'
        '"dhum":${f(dHum)},"dinc":${f(dInc)},"ddis":0.00,'
        '"a":$nivel,"inc_ok":true,"dis_ok":false,'
        '"hum_raw":$_crudoHum,"dis_raw":0}');
  }

  String _config() {
    String f(double v) => v.toStringAsFixed(2);
    final h = _limites['hum']!, i = _limites['inc']!, d = _limites['dis']!;
    return '{"cfg":1,"hum_seco":$_seco,"hum_mojado":$_mojado,'
        '"hum_am":${f(h[0])},"hum_ro":${f(h[1])},'
        '"inc_am":${f(i[0])},"inc_ro":${f(i[1])},'
        '"dis_am":${f(d[0])},"dis_ro":${f(d[1])},"buz_hz":$_buzHz,"buz_ms":$_buzMs}';
  }

  void _responder(List<String> lineas) {
    Timer(const Duration(milliseconds: 150), () {
      for (final l in lineas) {
        if (!_lineas.isClosed) _lineas.add(l);
      }
    });
  }

  void _reiniciarBase() {
    _baseCrudoHum = _crudoHum;
    _base = List.of(_actual);
  }

  @override
  Future<void> enviar(String texto) async {
    for (final linea in texto.toLowerCase().split(RegExp(r'[\r\n]+'))) {
      final p = linea.trim().split(RegExp(r'\s+'));
      if (p.first.isEmpty) continue;
      _responder(_ejecutar(p));
    }
  }

  List<String> _ejecutar(List<String> p) {
    switch (p.first) {
      case 'r':
        _reiniciarBase();
        return ['>> Linea base reiniciada'];
      case 'cfg':
        return [_config()];
      case 'fabrica':
        _seco = 800;
        _mojado = 350;
        _buzHz = 1200;
        _buzMs = 120;
        _limites
          ..['hum'] = [15, 25]
          ..['inc'] = [2.5, 5]
          ..['dis'] = [3, 6];
        return ['>> Valores de fabrica restaurados', _config()];
      case 'cal':
        var seco = _seco, mojado = _mojado;
        if (p.length == 2 && p[1] == 'seco') {
          seco = _crudoHum;
        } else if (p.length == 2 && p[1] == 'mojado') {
          mojado = _crudoHum;
        } else {
          return ['>> Error: use cal seco, cal mojado o cal <seco> <mojado>'];
        }
        if ((seco - mojado).abs() < 50) {
          return ['>> Error: seco y mojado deben diferir al menos 50 (rango 0-1023)'];
        }
        _seco = seco;
        _mojado = mojado;
        return ['>> Calibracion guardada', _config()];
      case 'umb':
        final maximo = {'hum': 100.0, 'inc': 45.0, 'dis': 60.0};
        final am = p.length == 4 ? double.tryParse(p[2]) : null;
        final ro = p.length == 4 ? double.tryParse(p[3]) : null;
        if (am == null || ro == null || !maximo.containsKey(p[1])) {
          return ['>> Error: use umb hum|inc|dis <amarilla> <roja>'];
        }
        if (am <= 0 || ro <= am || ro > maximo[p[1]]!) {
          return ['>> Error: limites fuera de rango (0 < amarilla < roja)'];
        }
        _limites[p[1]] = [am, ro];
        return ['>> Limites guardados', _config()];
      case 'buz':
        final prueba = p.length > 1 && p[1] == 'prueba';
        final nums = p.sublist(prueba ? 2 : 1);
        if (prueba && nums.isEmpty) return ['>> Probando buzzer'];
        final hz = nums.length == 2 ? int.tryParse(nums[0]) : null;
        final ms = nums.length == 2 ? int.tryParse(nums[1]) : null;
        if (hz == null || ms == null) return ['>> Error: use buz <hz> <ms> o buz prueba'];
        if (!(hz == 0 || (hz >= 200 && hz <= 5000)) || ms < 30 || ms > 500) {
          return ['>> Error: tono 0 o 200-5000 Hz y duracion 30-500 ms'];
        }
        if (prueba) return ['>> Probando buzzer'];
        _buzHz = hz;
        _buzMs = ms;
        return ['>> Buzzer guardado', _config()];
      default:
        return ['>> Error: comando no reconocido'];
    }
  }

  @override
  Future<void> cerrar() async {
    _arranque.cancel();
    _envio?.cancel();
    _lineas.close();
    _estados.close();
  }
}
