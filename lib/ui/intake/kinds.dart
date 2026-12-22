import '../agenda/intake_kinds.dart';
import '../handin/handin_intake.dart';
import 'intake_kind.dart';

/// 能认出来的几种，依登记的次序问模型、列类别。
///
/// 排在最前的是退路：模型给了不认识的种类时按它算。
const intakeKinds = <IntakeKind>[TodoIntake(), HandinIntake(), EventIntake()];
