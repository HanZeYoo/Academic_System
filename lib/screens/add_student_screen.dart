import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../database_helper.dart';
import '../services/email_service.dart';
import '../utils/avatar_utils.dart';
import '../utils/dialog_utils.dart';

class AddStudentScreen extends StatefulWidget {
  final Map<String, dynamic>? existingStudent;
  const AddStudentScreen({super.key, this.existingStudent});

  @override
  State<AddStudentScreen> createState() => _AddStudentScreenState();
}

class _AddStudentScreenState extends State<AddStudentScreen> {
  bool _isLoading = false;

  final TextEditingController _studentIdController = TextEditingController();
  final TextEditingController _firstNameController = TextEditingController();
  final TextEditingController _lastNameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _nfcUidController = TextEditingController();
  
  final TextEditingController _parentNameController = TextEditingController();
  final TextEditingController _parentContactController = TextEditingController();
  final TextEditingController _parentEmailController = TextEditingController();

  String? _selectedGradeLevel;
  String? _selectedSection;
  String? _profilePicture;

  @override
  void initState() {
    super.initState();
    if (widget.existingStudent != null) {
      final s = widget.existingStudent!;
      _studentIdController.text = s['student_id'] ?? '';
      
      final nameParts = (s['name'] ?? '').toString().split(' ');
      if (nameParts.length > 1) {
        _lastNameController.text = nameParts.last;
        _firstNameController.text = nameParts.sublist(0, nameParts.length - 1).join(' ');
      } else {
        _firstNameController.text = s['name'] ?? '';
      }
      
      _emailController.text = s['email'] ?? '';
      
      if (['Grade 7', 'Grade 8', 'Grade 9', 'Grade 10', 'Grade 11', 'Grade 12'].contains(s['grade_level'])) {
        _selectedGradeLevel = s['grade_level'];
      }
      if (['Section A', 'Section B', 'Section C', 'Section D'].contains(s['section'])) {
        _selectedSection = s['section'];
      }
      
      _parentNameController.text = s['parent_name'] ?? '';
      _parentContactController.text = s['parent_contact'] ?? '';
      _parentEmailController.text = s['parent_email'] ?? '';
      _nfcUidController.text = s['nfc_uid']?.toString() ?? '';
      _profilePicture = s['profile_picture']?.toString();
    }
  }

  @override
  void dispose() {
    _studentIdController.dispose();
    _firstNameController.dispose();
    _lastNameController.dispose();
    _emailController.dispose();
    _nfcUidController.dispose();
    _parentNameController.dispose();
    _parentContactController.dispose();
    _parentEmailController.dispose();
    super.dispose();
  }

  Future<void> _saveStudent() async {
    if (_studentIdController.text.isEmpty ||
        _firstNameController.text.isEmpty ||
        _lastNameController.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please fill all required fields.')),
      );
      return;
    }

    final rawStudentId = _studentIdController.text.trim();
    final cleanStudentId = rawStudentId.replaceAll(RegExp(r'[\s\-]'), '');
    final isValidNeuId = RegExp(r'^\d{2}-\d{4}-\d{3}$').hasMatch(rawStudentId) || RegExp(r'^\d{9}$').hasMatch(cleanStudentId);
    final isValidLrn = RegExp(r'^\d{12}$').hasMatch(cleanStudentId);

    if (!isValidNeuId && !isValidLrn) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Student ID must be a 9-digit NEU ID (e.g. 24-1234-567 or 241234567) or a 12-digit DepEd LRN.',
            style: TextStyle(color: Colors.white),
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final emailToCheck = _emailController.text.trim();
    if (emailToCheck.isNotEmpty) {
      if (!RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$').hasMatch(emailToCheck)) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please enter a valid email address.')));
        return;
      }
      if (!emailToCheck.endsWith('.com') && !emailToCheck.endsWith('.ph')) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Email must end with .com or .ph')));
        return;
      }
      final existingUser = await DatabaseHelper().getUserByUsername(emailToCheck);
      if (existingUser != null && (widget.existingStudent == null || widget.existingStudent!['email'] != emailToCheck)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Email already exists! Please use a different email.')));
        }
        return;
      }
    }

    final parentEmailToCheck = _parentEmailController.text.trim();
    Map<String, dynamic>? existingParentUser;
    if (parentEmailToCheck.isNotEmpty) {
      if (!RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$').hasMatch(parentEmailToCheck)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please enter a valid guardian email address.')));
        }
        return;
      }
      if (!parentEmailToCheck.endsWith('.com') && !parentEmailToCheck.endsWith('.ph')) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Guardian email must end with .com or .ph')));
        }
        return;
      }
      if (emailToCheck.isNotEmpty && parentEmailToCheck == emailToCheck) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Parent email cannot be the same as student email.')));
        }
        return;
      }
      existingParentUser = await DatabaseHelper().getUserByUsername(parentEmailToCheck);
      if (existingParentUser != null && existingParentUser['role'] != 'parent') {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Guardian email is already used by a non-parent account.')));
        }
        return;
      }
    }

    setState(() => _isLoading = true);

    // --- DUPLICATE CHECKS ---
    final dbHelper = DatabaseHelper();
    
    // Check if Student ID exists (only if adding new or changing ID)
    if (widget.existingStudent == null || widget.existingStudent!['student_id'] != rawStudentId) {
      final existingStudentId = await dbHelper.getStudentByStudentId(rawStudentId);
      if (existingStudentId != null) {
        setState(() => _isLoading = false);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Error: Student ID already exists!'),
            backgroundColor: Colors.red,
          ));
        }
        return;
      }
    }

    // Check if Email exists (only if adding new or changing Email)
    if (widget.existingStudent == null || widget.existingStudent!['email'] != _emailController.text) {
      final existingEmail = await dbHelper.getStudentByEmail(_emailController.text);
      if (existingEmail != null) {
        setState(() => _isLoading = false);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Error: Student Email already exists!'),
            backgroundColor: Colors.red,
          ));
        }
        return;
      }
    }

    final fullName = '${_firstNameController.text} ${_lastNameController.text}';
    final normalizedNfcUid = DatabaseHelper.normalizeNfcUid(_nfcUidController.text);
    final existingNfcUid = widget.existingStudent != null
        ? DatabaseHelper.normalizeNfcUid(widget.existingStudent!['nfc_uid']?.toString())
        : null;

    if (normalizedNfcUid != null && normalizedNfcUid != existingNfcUid) {
      final nfcOwner = await dbHelper.getStudentByNfcUid(normalizedNfcUid);
      if (nfcOwner != null) {
        setState(() => _isLoading = false);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Error: RFID / NFC UID is already assigned to another student!'),
            backgroundColor: Colors.red,
          ));
        }
        return;
      }
    }

    if (widget.existingStudent != null) {
      await DatabaseHelper().updateStudent(
        widget.existingStudent!['id'],
        oldEmail: widget.existingStudent!['email']?.toString(),
        studentId: rawStudentId,
        name: fullName,
        gradeLevel: _selectedGradeLevel ?? 'N/A',
        section: _selectedSection ?? 'N/A',
        email: emailToCheck,
        parentName: _parentNameController.text.trim().isNotEmpty ? _parentNameController.text.trim() : null,
        parentContact: _parentContactController.text.trim().isNotEmpty ? _parentContactController.text.trim() : null,
        parentEmail: parentEmailToCheck.isNotEmpty ? parentEmailToCheck : null,
        nfcUid: normalizedNfcUid,
        clearNfcUid: normalizedNfcUid == null,
      );
    } else {
      final parentAlreadyExists = parentEmailToCheck.isNotEmpty && existingParentUser != null;
      final parentNameValue = _parentNameController.text.trim();
      final parentContactValue = _parentContactController.text.trim();
      final studentDefaultPassword = DatabaseHelper.defaultStudentPassword(rawStudentId);

      await DatabaseHelper().addStudent(
        studentId: rawStudentId,
        name: fullName,
        gradeLevel: _selectedGradeLevel ?? 'N/A',
        section: _selectedSection ?? 'N/A',
        email: emailToCheck,
        parentEmail: parentEmailToCheck,
        parentName: parentNameValue.isNotEmpty ? parentNameValue : null,
        parentContact: parentContactValue.isNotEmpty ? parentContactValue : null,
        nfcUid: normalizedNfcUid,
      );

      // Send Welcome Email to Student & Parent
      if (emailToCheck.isNotEmpty) {
        try {
          await EmailService.sendEmail(
            toEmail: emailToCheck,
            subject: 'Welcome to the Academic System!',
            messageText: 'Hello $fullName,<br><br>Your student account has been created successfully.<br><br><b>Username/Email:</b> $emailToCheck<br><b>Temporary Password:</b> $studentDefaultPassword<br><br>Please log in to your account and change your password immediately.',
          );
        } catch (e) {
          debugPrint('Failed to send student welcome email: $e');
        }
      }

      if (parentEmailToCheck.isNotEmpty) {
        final greetingName = parentNameValue.isNotEmpty ? parentNameValue : 'Parent/Guardian';
        try {
          if (!parentAlreadyExists) {
            await EmailService.sendEmail(
              toEmail: parentEmailToCheck,
              subject: 'Parent Portal - Academic System',
              messageText: 'Hello $greetingName,<br><br>Your parent account for the Academic System has been created successfully. You can now monitor $fullName\'s academic progress.<br><br><b>Username/Email:</b> $parentEmailToCheck<br><b>Temporary Password:</b> parent123<br><br>Please log in to your account to get started and change your password.',
            );
          } else {
            await EmailService.sendEmail(
              toEmail: parentEmailToCheck,
              subject: 'Parent Portal - Student Linked',
              messageText: 'Hello $greetingName,<br><br>Student <b>$fullName</b> has been linked to your existing Parent Portal account (<b>$parentEmailToCheck</b>). You can log in with your existing password to monitor their academic progress.',
            );
          }
        } catch (e) {
          debugPrint('Failed to send parent welcome email: $e');
        }
      }
    }

    if (_profilePicture != null) {
      await DatabaseHelper().updateStudentProfilePicture(_emailController.text.trim(), _profilePicture!);
    }

    setState(() => _isLoading = false);

    if (mounted) {
      await AestheticDialogs.showSuccessDialog(
        context,
        title: 'Student Saved',
        message: 'Student details have been saved successfully!',
      );
      if (mounted) {
        Navigator.pop(context, true);
      }
    }
  }

  void _confirmDelete() {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Move to Archive'),
        content: Text('Are you sure you want to delete ${widget.existingStudent!['name']}? This record will be moved to Archive and will be permanently deleted after 30 days.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(dialogCtx);
              setState(() => _isLoading = true);
              try {
                final id = int.tryParse(widget.existingStudent!['id']?.toString() ?? '') ?? 0;
                final studentId = widget.existingStudent!['student_id']?.toString();
                await DatabaseHelper().softDeleteStudent(id, studentId: studentId);
                if (mounted) {
                  setState(() => _isLoading = false);
                  await AestheticDialogs.showSuccessDialog(
                    context,
                    title: 'Moved to Archive',
                    message: 'Student record was successfully moved to Archive.',
                  );
                  if (mounted) {
                    Navigator.pop(context, true);
                  }
                }
              } catch (e) {
                if (mounted) {
                  setState(() => _isLoading = false);
                  AestheticDialogs.showErrorDialog(context, 'Archive Error', 'Failed to move to archive: $e');
                }
              }
            },
            child: const Text('Move to Archive', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  bool get _hasUnsavedInput {
    if (widget.existingStudent != null) return true;
    return _studentIdController.text.isNotEmpty ||
        _firstNameController.text.isNotEmpty ||
        _lastNameController.text.isNotEmpty ||
        _emailController.text.isNotEmpty ||
        _parentNameController.text.isNotEmpty ||
        _parentContactController.text.isNotEmpty ||
        _parentEmailController.text.isNotEmpty;
  }

  Future<bool> _onWillPop() async {
    if (!_hasUnsavedInput) return true;
    final shouldDiscard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: const [
            Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 24),
            SizedBox(width: 8),
            Text('Discard Changes?'),
          ],
        ),
        content: const Text(
          'You have unsaved student information. Are you sure you want to discard your changes and leave?',
          style: TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Stay & Continue Editing', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade600,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Discard', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    return shouldDiscard ?? false;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldPop = await _onWillPop();
        if (shouldPop && context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF0F4F9),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0F52BA),
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () async {
              final shouldPop = await _onWillPop();
              if (shouldPop && context.mounted) {
                Navigator.pop(context);
              }
            },
          ),
          actions: [
            if (widget.existingStudent != null)
              IconButton(
                icon: const Icon(Icons.delete_outline, color: Colors.white),
                onPressed: _confirmDelete,
              ),
          Padding(
            padding: const EdgeInsets.only(right: 16.0),
            child: CircleAvatar(
              backgroundColor: Colors.white,
              radius: 16,
              child: const Icon(Icons.person, color: Color(0xFF0F52BA), size: 20),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(20.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.existingStudent != null ? 'Edit Student' : 'Add Student',
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                widget.existingStudent != null ? 'Update student record details' : 'Create a new student record',
                style: const TextStyle(fontSize: 15, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 24),

              // Upload Photo Section
              _buildSectionContainer(
                child: InkWell(
                  onTap: () async {
                    final photo = await AvatarUtils.showPhotoPickerModal(
                      context: context,
                      primaryColor: const Color(0xFF0F52BA),
                      hasExistingPhoto: _profilePicture != null && _profilePicture!.isNotEmpty,
                    );
                    if (photo != null) {
                      setState(() {
                        _profilePicture = photo.isEmpty ? null : photo;
                      });
                    }
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Row(
                    children: [
                      if (_profilePicture != null && _profilePicture!.isNotEmpty)
                        Stack(
                          children: [
                            AvatarUtils.buildAvatar(
                              photo: _profilePicture,
                              radius: 40,
                              foregroundColor: const Color(0xFF0F52BA),
                            ),
                            Positioned(
                              bottom: 0,
                              right: 0,
                              child: Container(
                                padding: const EdgeInsets.all(4),
                                decoration: const BoxDecoration(
                                  color: Color(0xFF0F52BA),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(Icons.edit, color: Colors.white, size: 12),
                              ),
                            ),
                          ],
                        )
                      else
                        CustomPaint(
                          painter: _DashedCirclePainter(color: const Color(0xFF93C5FD)),
                          child: Container(
                            width: 80,
                            height: 80,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.transparent,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: const [
                                Icon(Icons.add_a_photo, color: Color(0xFF0F52BA), size: 28),
                                SizedBox(height: 4),
                                Text(
                                  'Upload Photo',
                                  style: TextStyle(
                                    color: Color(0xFF0F52BA),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(width: 20),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _profilePicture != null && _profilePicture!.isNotEmpty
                                  ? 'Photo Selected (Tap to change)'
                                  : 'Add a photo to personalize',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1E293B),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _profilePicture != null && _profilePicture!.isNotEmpty
                                  ? 'Student profile picture is ready to save.'
                                  : 'JPG, PNG up to 2MB.',
                              style: const TextStyle(fontSize: 13, color: Color(0xFF64748B)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Student Information Section
              _buildSectionContainer(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: const [
                        Icon(Icons.person, color: Color(0xFF0F52BA), size: 20),
                        SizedBox(width: 8),
                        Text(
                          'Student Information',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    _buildTextField(
                      label: 'Student ID / LRN',
                      hint: 'e.g. 24-1234-567 (NEU) or 12-digit LRN',
                      isRequired: true,
                      controller: _studentIdController,
                      keyboardType: TextInputType.text,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[\d\-]')),
                        LengthLimitingTextInputFormatter(14),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: _buildTextField(
                            label: 'First Name',
                            hint: 'Enter first name',
                            isRequired: true,
                            controller: _firstNameController,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildTextField(
                            label: 'Middle Name',
                            hint: 'Enter middle name',
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildTextField(
                            label: 'Last Name',
                            hint: 'Enter last name',
                            isRequired: true,
                            controller: _lastNameController,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: _buildDropdown(
                            label: 'Grade Level',
                            hint: 'Select grade level',
                            isRequired: true,
                            value: _selectedGradeLevel,
                            items: const ['Grade 7', 'Grade 8', 'Grade 9', 'Grade 10', 'Grade 11', 'Grade 12'],
                            onChanged: (val) => setState(() => _selectedGradeLevel = val),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildDropdown(
                            label: 'Section',
                            hint: 'Select section',
                            isRequired: true,
                            value: _selectedSection,
                            items: const ['Section A', 'Section B', 'Section C', 'Section D'],
                            onChanged: (val) => setState(() => _selectedSection = val),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _buildTextField(
                      label: 'Email Address',
                      hint: 'Enter email address',
                      controller: _emailController,
                      keyboardType: TextInputType.emailAddress,
                      inputFormatters: [
                        TextInputFormatter.withFunction((oldValue, newValue) => newValue.copyWith(text: newValue.text.toLowerCase())),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _buildTextField(
                      label: 'RFID / NFC UID (Optional)',
                      hint: 'e.g. 04:A1:2B:3C (or leave blank to scan later)',
                      controller: _nfcUidController,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              _buildSectionContainer(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: const [
                        Icon(Icons.family_restroom, color: Color(0xFF0F52BA), size: 20),
                        SizedBox(width: 8),
                        Text(
                          'Guardian Information',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Parent/guardian contact and Parent Portal account details (optional).',
                      style: TextStyle(fontSize: 14, color: Color(0xFF64748B)),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: _buildTextField(
                            label: 'Guardian Name',
                            hint: 'Enter guardian name',
                            controller: _parentNameController,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildTextField(
                            label: 'Guardian Contact',
                            hint: 'Enter contact number',
                            controller: _parentContactController,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _buildTextField(
                      label: 'Guardian Email',
                      hint: 'Enter guardian email',
                      controller: _parentEmailController,
                      keyboardType: TextInputType.emailAddress,
                      inputFormatters: [
                        TextInputFormatter.withFunction((oldValue, newValue) => newValue.copyWith(text: newValue.text.toLowerCase())),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Account Setup Section
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEFF6FF),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFFBFDBFE)),
                        ),
                        child: const Icon(Icons.security, color: Color(0xFF0F52BA), size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: const [
                            Text(
                              'Account Setup',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Credentials are created automatically for the student (and parent, if guardian email is provided).',
                              style: TextStyle(fontSize: 14, color: Color(0xFF64748B)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFDBEAFE)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            const CircleAvatar(
                              radius: 24,
                              backgroundColor: Color(0xFFDBEAFE),
                              child: Icon(Icons.mail_outline, color: Color(0xFF0F52BA)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: const [
                                  Text('Login / Username',
                                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                                  SizedBox(height: 2),
                                  Text('Student Email',
                                      style: TextStyle(
                                          fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF1E293B))),
                                  SizedBox(height: 2),
                                  Text('Used to sign in to the system',
                                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12.0),
                          child: Divider(color: Color(0xFFBFDBFE), thickness: 1, height: 1),
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            const CircleAvatar(
                              radius: 24,
                              backgroundColor: Color(0xFFDBEAFE),
                              child: Icon(Icons.lock_outline, color: Color(0xFF0F52BA)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Text('Default Password',
                                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                                  const SizedBox(height: 2),
                                  ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: _studentIdController,
                                    builder: (context, value, _) {
                                      final enteredId = value.text.trim();
                                      return Text(
                                        enteredId.isNotEmpty ? enteredId : 'Student LRN',
                                        style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF1E293B),
                                        ),
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 2),
                                  const Text('Uses  • Change after first login',
                                      style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              // Action Buttons
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () async {
                        final shouldPop = await _onWillPop();
                        if (shouldPop && context.mounted) {
                          Navigator.pop(context);
                        }
                      },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        backgroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFF0F52BA)),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      child: const Text(
                        'Cancel',
                        style: TextStyle(color: Color(0xFF0F52BA), fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _isLoading ? null : _saveStudent,
                      icon: _isLoading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                            )
                          : const Icon(Icons.save, size: 20),
                      label: Text(
                        _isLoading ? 'Saving...' : 'Save Student',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        backgroundColor: const Color(0xFF0F52BA),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    ),
  ),
),
);
}

  Widget _buildSectionContainer({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _buildLabel(String text, {bool isRequired = false, String? suffix}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: RichText(
        text: TextSpan(
          text: text,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF1E293B)),
          children: [
            if (suffix != null)
              TextSpan(
                text: suffix,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.normal, color: Color(0xFF64748B)),
              ),
            if (isRequired)
              const TextSpan(
                text: ' *',
                style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextField({
    required String label,
    required String hint,
    bool isRequired = false,
    String? labelSuffix,
    bool enabled = true,
    IconData? suffixIcon,
    int maxLines = 1,
    TextEditingController? controller,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildLabel(label, isRequired: isRequired, suffix: labelSuffix),
        TextField(
          controller: controller,
          enabled: enabled,
          maxLines: maxLines,
          keyboardType: keyboardType,
          inputFormatters: inputFormatters,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 14),
            filled: true,
            fillColor: enabled ? Colors.white : const Color(0xFFF8FAFC),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
            ),
            disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
            ),
            suffixIcon: suffixIcon != null
                ? Icon(suffixIcon, color: const Color(0xFF94A3B8), size: 20)
                : null,
          ),
        ),
      ],
    );
  }

  Widget _buildDropdown({
    required String label,
    required String hint,
    bool isRequired = false,
    required List<String> items,
    String? value,
    required ValueChanged<String?> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildLabel(label, isRequired: isRequired),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              value: value,
              hint: Text(hint,
                  style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 14),
                  overflow: TextOverflow.ellipsis),
              icon: const Icon(Icons.keyboard_arrow_down, color: Color(0xFF94A3B8)),
              items: items.map((String item) {
                return DropdownMenuItem<String>(
                  value: item,
                  child: Text(item,
                      style: const TextStyle(color: Color(0xFF1E293B), fontSize: 14),
                      overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDatePicker({
    required String label,
    required String hint,
    bool isRequired = false,
    VoidCallback? onTap,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildLabel(label, isRequired: isRequired),
        GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    hint,
                    style: TextStyle(
                      color: hint.contains('/') ? const Color(0xFF1E293B) : const Color(0xFF94A3B8),
                      fontSize: 14,
                    ),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.calendar_today_outlined, color: Color(0xFF94A3B8), size: 18),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DashedCirclePainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final double dashWidth;
  final double dashSpace;

  _DashedCirclePainter({
    required this.color,
    this.strokeWidth = 1,
    this.dashWidth = 4,
    this.dashSpace = 4,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    final double radius = size.width / 2;
    final double circumference = 2 * 3.141592653589793 * radius;
    final int dashCount = (circumference / (dashWidth + dashSpace)).floor();

    for (int i = 0; i < dashCount; ++i) {
      final double startAngle = (i * (dashWidth + dashSpace)) / radius;
      final double sweepAngle = dashWidth / radius;
      canvas.drawArc(
        Rect.fromCircle(center: Offset(radius, radius), radius: radius),
        startAngle,
        sweepAngle,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
