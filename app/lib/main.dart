import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'firebase_options.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import 'package:url_launcher/url_launcher.dart'; // PACOTE DE VÍDEO
import 'login_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const ProntoSocorroApp());
}

class ProntoSocorroApp extends StatelessWidget {
  const ProntoSocorroApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pronto-Socorro Dr. Feridas',
      theme: ThemeData(
        primarySwatch: Colors.red,
        scaffoldBackgroundColor: Colors.grey[100],
      ),
      home: const LoginScreen(), // Agora começa na tela de Login!
      debugShowCheckedModeBanner: false,
    );
  }
}

class FilaEsperaScreen extends StatefulWidget {
  const FilaEsperaScreen({super.key});

  @override
  State<FilaEsperaScreen> createState() => _FilaEsperaScreenState();
}

// Etapas do paciente: 0 = Motivo, 1 = Triagem, 2 = Fila
class _FilaEsperaScreenState extends State<FilaEsperaScreen> {
  late IO.Socket socket;
  int etapa = 0;
  String? motivoSelecionado;
  final TextEditingController _triagemController = TextEditingController();

  // Estado da fila
  int minhaPosicao = 0;
  int totalFila = 0;
  List filaPublica = [];
  int tempoMedioMin = 10;

  // Relógio regressivo (máx. = posição x tempo médio)
  Timer? _timer;
  DateTime? _previsao;
  Duration _restante = Duration.zero;

  static const motivos = [
    'Ferida / Curativo',
    'Retorno de consulta',
    'Dor ou inchaço',
    'Receita / Atestado',
    'Outro',
  ];

  @override
  void initState() {
    super.initState();
    conectarServidor();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    if (!mounted || _previsao == null || etapa != 2) return;
    final r = _previsao!.difference(DateTime.now());
    setState(() => _restante = r.isNegative ? Duration.zero : r);
  }

  void conectarServidor() {
    socket = IO.io('https://dr-feridas-telemedicina.onrender.com', IO.OptionBuilder()
      .setTransports(['websocket'])
      .disableAutoConnect()
      .build());

    socket.connect();
    socket.onConnect((_) => print('Conectado ao Servidor do Pronto-Socorro'));

    // Fila pública (sem dados sensíveis dos outros pacientes)
    socket.on('atualizacaoFila', (dados) {
      if (!mounted) return;
      setState(() {
        filaPublica = (dados['fila'] as List?) ?? [];
        totalFila = dados['total'] ?? filaPublica.length;
        tempoMedioMin = dados['tempoMedioMin'] ?? 10;
      });
    });

    // Minha posição + tempo estimado: reinicia o relógio quando a fila anda
    socket.on('minhaPosicao', (dados) {
      if (!mounted) return;
      setState(() {
        minhaPosicao = dados['posicao'];
        final espera = Duration(minutes: dados['esperaMin'] as int);
        _previsao = DateTime.now().add(espera);
        _restante = espera;
      });
    });

    socket.on('suaVez', (dados) {
      if (!mounted) return;
      String salaVideo = dados['salaVideo'];
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('Chegou sua vez!', style: TextStyle(color: Colors.green)),
          content: const Text('O médico está pronto para iniciar a chamada de vídeo.'),
          actions: [
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(context);
                setState(() {
                  etapa = 0;
                  _previsao = null;
                  _triagemController.clear();
                  motivoSelecionado = null;
                });
                final url = Uri.parse('https://meet.ffmuc.net/$salaVideo?config.disableDeepLinking=true');
                if (await canLaunchUrl(url)) {
                  await launchUrl(url, mode: LaunchMode.externalApplication);
                } else if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Erro ao abrir o vídeo. Tente novamente.')),
                  );
                }
              },
              child: const Text('Entrar na Consulta'),
            )
          ],
        ),
      );
    });
  }

  String get _nomePaciente {
    final user = FirebaseAuth.instance.currentUser;
    return user?.displayName ?? user?.email?.split('@')[0] ?? 'Paciente';
  }

  void _finalizarTriagem() {
    var triagem = _triagemController.text.trim();
    if (triagem.isEmpty) triagem = 'Sem descrição adicional';
    socket.emit('entrarFila', {
      'nome': _nomePaciente,
      'motivo': motivoSelecionado ?? 'Outro',
      'triagem': triagem,
    });
    setState(() => etapa = 2);
  }

  void _sairDaFila() {
    socket.emit('sairFila');
    setState(() {
      etapa = 0;
      _previsao = null;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    socket.dispose();
    _triagemController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pronto-Socorro Online', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.red[800],
        elevation: 0,
        centerTitle: true,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: etapa == 0
                ? _buildMotivo()
                : etapa == 1
                    ? _buildTriagem()
                    : _buildPainelFila(),
          ),
        ),
      ),
    );
  }

  // ---------- ETAPA 1: MOTIVO ----------
  Widget _buildMotivo() {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.local_hospital, size: 64, color: Colors.red),
            const SizedBox(height: 16),
            Text('Olá, $_nomePaciente!',
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text('Qual o motivo da consulta?', style: TextStyle(color: Colors.grey[600], fontSize: 16)),
            const SizedBox(height: 20),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: motivos
                  .map((m) => ChoiceChip(
                        label: Text(m),
                        selected: motivoSelecionado == m,
                        selectedColor: Colors.red[100],
                        onSelected: (_) => setState(() => motivoSelecionado = m),
                      ))
                  .toList(),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red[700],
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: motivoSelecionado == null ? null : () => setState(() => etapa = 1),
                child: const Text('CONTINUAR PARA A TRIAGEM',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- ETAPA 2: TRIAGEM ----------
  Widget _buildTriagem() {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.assignment, size: 56, color: Colors.red),
            const SizedBox(height: 16),
            const Text('Triagem', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Chip(label: Text('Motivo: $motivoSelecionado')),
            const SizedBox(height: 12),
            Text('Descreva o seu caso para o médico se preparar.',
                style: TextStyle(color: Colors.grey[600]), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            TextField(
              controller: _triagemController,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'Descreva o seu caso',
                hintText: 'Onde é, há quanto tempo, se tem dor, febre, secreção...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                TextButton(onPressed: () => setState(() => etapa = 0), child: const Text('Voltar')),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 50,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red[700],
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: _finalizarTriagem,
                      child: const Text('ENTRAR NA FILA',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------- ETAPA 3: FILA ----------
  String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Widget _buildPainelFila() {
    return Column(
      children: [
        const Text('Aguarde o seu atendimento...',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.black87),
            textAlign: TextAlign.center),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: _caixaIndicador(
                titulo: 'SUA POSIÇÃO',
                valor: minhaPosicao > 0 ? '$minhaPosicaoº' : '-',
                icone: Icons.format_list_numbered,
                cor: Colors.red,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: _caixaIndicador(
                titulo: 'TEMPO ESTIMADO',
                valor: _previsao == null ? '--:--' : _fmt(_restante),
                icone: Icons.timer,
                cor: Colors.orange[800]!,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text('Média de $tempoMedioMin min por atendimento',
            style: TextStyle(color: Colors.grey[600], fontSize: 13)),
        const SizedBox(height: 24),
        Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.group, color: Colors.blueGrey),
                    const SizedBox(width: 8),
                    Text('Fila de atendimento ($totalFila)',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ],
                ),
                const Divider(),
                ...filaPublica.map((p) {
                  final souEu = p['posicao'] == minhaPosicao;
                  return Container(
                    margin: const EdgeInsets.symmetric(vertical: 3),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: souEu ? Colors.red[50] : Colors.grey[100],
                      borderRadius: BorderRadius.circular(8),
                      border: souEu ? Border.all(color: Colors.red) : null,
                    ),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 14,
                          backgroundColor: souEu ? Colors.red : Colors.grey[400],
                          child: Text('${p['posicao']}',
                              style: const TextStyle(color: Colors.white, fontSize: 12)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(child: Text(p['nome'] ?? 'Paciente')),
                        if (souEu)
                          const Text('Você', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        TextButton.icon(
          onPressed: _sairDaFila,
          icon: const Icon(Icons.exit_to_app, color: Colors.grey),
          label: const Text('Sair da fila', style: TextStyle(color: Colors.grey)),
        ),
      ],
    );
  }

  Widget _caixaIndicador({required String titulo, required String valor, required IconData icone, required Color cor}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cor, width: 3),
        boxShadow: [BoxShadow(color: cor.withOpacity(0.2), blurRadius: 12, spreadRadius: 2)],
      ),
      child: Column(
        children: [
          Icon(icone, color: cor),
          const SizedBox(height: 4),
          Text(titulo, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.grey)),
          Text(valor, style: TextStyle(fontSize: 40, fontWeight: FontWeight.bold, color: cor)),
        ],
      ),
    );
  }
}
