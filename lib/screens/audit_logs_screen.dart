import 'package:flutter/material.dart';
import '../database_helper.dart';
import '../widgets/show_more_controls.dart';
import '../widgets/skeleton_loader.dart';

class AuditLogsScreen extends StatefulWidget {
  const AuditLogsScreen({super.key});

  @override
  State<AuditLogsScreen> createState() => _AuditLogsScreenState();
}

class _AuditLogsScreenState extends State<AuditLogsScreen> {
  static const int _batchSize = 20;

  bool _isLoading = true;
  bool _tableMissing = false;
  String? _errorMessage;
  List<Map<String, dynamic>> _logs = [];
  String _searchQuery = '';
  String _selectedCategory = 'All';
  int _visibleCount = _batchSize;

  static const List<String> _categories = [
    'All',
    'Grades',
    'Users',
    'Deadlines',
    'Rollover',
    'Archive',
  ];

  @override
  void initState() {
    super.initState();
    _loadLogs();
  }

  Future<void> _loadLogs() async {
    setState(() {
      _isLoading = true;
      _tableMissing = false;
      _errorMessage = null;
    });

    try {
      final logs = await DatabaseHelper().getAuditLogs(limit: 250);
      if (mounted) {
        setState(() {
          _logs = logs;
          _visibleCount = _batchSize;
          _isLoading = false;
        });
      }
    } catch (e) {
      final msg = e.toString().toLowerCase();
      final missing = msg.contains('audit_logs') &&
          (msg.contains('does not exist') ||
              msg.contains('schema cache') ||
              msg.contains('pgrst205'));
      if (mounted) {
        setState(() {
          _tableMissing = missing;
          _errorMessage = missing ? null : e.toString();
          _isLoading = false;
        });
      }
    }
  }

  bool _matchesCategory(Map<String, dynamic> log) {
    if (_selectedCategory == 'All') return true;
    final action = (log['action'] ?? '').toString().toUpperCase();
    switch (_selectedCategory) {
      case 'Grades':
        return action.contains('SCORE') || action.contains('GRADE');
      case 'Users':
        return action.contains('USER') || action.contains('PASSWORD');
      case 'Deadlines':
        return action.contains('DEADLINE');
      case 'Rollover':
        return action.contains('ROLLOVER');
      case 'Archive':
        return action.contains('ARCHIVE') || action.contains('DELETE');
      default:
        return true;
    }
  }

  List<Map<String, dynamic>> get _filteredLogs {
    final q = _searchQuery.trim().toLowerCase();
    return _logs.where((log) {
      if (!_matchesCategory(log)) return false;
      if (q.isEmpty) return true;
      final actor = (log['actor_email'] ?? '').toString().toLowerCase();
      final action = (log['action'] ?? '').toString().toLowerCase();
      final target = (log['target_id'] ?? '').toString().toLowerCase();
      final details = (log['details'] ?? '').toString().toLowerCase();
      return actor.contains(q) ||
          action.contains(q) ||
          target.contains(q) ||
          details.contains(q);
    }).toList();
  }

  Color _actionColor(String action) {
    final a = action.toUpperCase();
    if (a.contains('DELETE')) return const Color(0xFFDC2626);
    if (a.contains('ARCHIVE')) return const Color(0xFFD97706);
    if (a.contains('PASSWORD') || a.contains('USER')) return const Color(0xFF7C3AED);
    if (a.contains('DEADLINE')) return const Color(0xFF0284C7);
    if (a.contains('ROLLOVER')) return const Color(0xFF0F766E);
    return const Color(0xFF059669);
  }

  IconData _actionIcon(String action) {
    final a = action.toUpperCase();
    if (a.contains('DELETE')) return Icons.delete_forever_rounded;
    if (a.contains('ARCHIVE')) return Icons.archive_rounded;
    if (a.contains('PASSWORD')) return Icons.lock_reset_rounded;
    if (a.contains('USER')) return Icons.manage_accounts_rounded;
    if (a.contains('DEADLINE')) return Icons.event_busy_rounded;
    if (a.contains('ROLLOVER')) return Icons.autorenew_rounded;
    return Icons.edit_note_rounded;
  }

  String _formatTimestamp(dynamic raw) {
    if (raw == null) return '';
    final dt = DateTime.tryParse(raw.toString())?.toLocal();
    if (dt == null) return raw.toString();
    final hh = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final mm = dt.minute.toString().padLeft(2, '0');
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '${dt.month}/${dt.day}/${dt.year} • $hh:$mm $ampm';
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return SkeletonPresets.cardList(itemCount: 6, showHeader: true);
    }

    if (_tableMissing) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 480),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFFDE68A)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.storage_rounded, size: 44, color: Color(0xFFD97706)),
                const SizedBox(height: 12),
                const Text(
                  'Audit Logs Table Not Set Up Yet',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Run the updated supabase/rls_policies.sql script in your Supabase SQL Editor to create the audit_logs table and enable activity tracking.',
                  style: TextStyle(fontSize: 13, color: Color(0xFF475569), height: 1.45),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: _loadLogs,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final filtered = _filteredLogs;
    final visible = takeVisibleItems(filtered, _visibleCount);

    return RefreshIndicator(
      onRefresh: _loadLogs,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E66B4).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.history_edu_rounded, color: Color(0xFF1E66B4)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'System Audit Logs',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                    ),
                    Text(
                      '${filtered.length} recorded event${filtered.length == 1 ? '' : 's'}',
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh logs',
                onPressed: _loadLogs,
                icon: const Icon(Icons.refresh_rounded, color: Color(0xFF1E66B4)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            onChanged: (val) => setState(() {
              _searchQuery = val;
              _visibleCount = _batchSize;
            }),
            decoration: InputDecoration(
              hintText: 'Search by actor email, action, or details...',
              prefixIcon: const Icon(Icons.search_rounded),
              filled: true,
              fillColor: Colors.white,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _categories.map((cat) {
                final selected = _selectedCategory == cat;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(cat),
                    selected: selected,
                    onSelected: (_) => setState(() {
                      _selectedCategory = cat;
                      _visibleCount = _batchSize;
                    }),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 14),
          if (_errorMessage != null)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFECACA)),
              ),
              child: Text(
                'Error loading audit logs: $_errorMessage',
                style: const TextStyle(color: Color(0xFFB91C1C), fontSize: 13),
              ),
            )
          else if (visible.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: const Column(
                children: [
                  Icon(Icons.fact_check_outlined, size: 40, color: Color(0xFF94A3B8)),
                  SizedBox(height: 10),
                  Text(
                    'No audit events found',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF334155)),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Sensitive actions such as grade saves, deadline updates, and user management will appear here.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                  ),
                ],
              ),
            )
          else ...[
            ...visible.map((log) {
              final action = (log['action'] ?? 'ACTION').toString();
              final color = _actionColor(action);
              final actor = (log['actor_email'] ?? 'system').toString();
              final role = (log['actor_role'] ?? '').toString();
              final target = (log['target_id'] ?? log['target_type'] ?? '').toString();
              final details = (log['details'] ?? '').toString();
              final ts = _formatTimestamp(log['created_at']);

              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(_actionIcon(action), color: color, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  action.replaceAll('_', ' '),
                                  style: TextStyle(
                                    color: color,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              if (role.isNotEmpty)
                                Text(
                                  role.toUpperCase(),
                                  style: const TextStyle(fontSize: 10, color: Color(0xFF64748B), fontWeight: FontWeight.w600),
                                ),
                              if (ts.isNotEmpty)
                                Text(
                                  ts,
                                  style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            actor,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: Color(0xFF0F172A)),
                          ),
                          if (target.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              'Target: $target',
                              style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
                            ),
                          ],
                          if (details.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              details,
                              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
            ShowMoreControls(
              visibleCount: _visibleCount,
              totalItems: filtered.length,
              step: _batchSize,
              accentColor: const Color(0xFF1E66B4),
              onShowMore: () => setState(() => _visibleCount += _batchSize),
              onShowLess: () => setState(() => _visibleCount = _batchSize),
            ),
          ],
        ],
      ),
    );
  }
}
