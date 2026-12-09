USE DangKyHocPhan;
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ============================================================================
   5. TRIGGER NGHIỆP VỤ LỊCH HỌC & NHẬT KÝ KIỂM TOÁN (audit_logs JSON)
   ============================================================================ */

-- 5.1. Trigger chặn vượt sức chứa phòng học (BR13) & trùng lịch phòng/giảng viên (BR07)
CREATE OR ALTER TRIGGER dbo.trg_schedules_check
ON dbo.schedules
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    -- Kiểm tra sức chứa phòng học (BR13)
    IF EXISTS (
        SELECT 1
        FROM inserted i
        INNER JOIN dbo.course_sections cs ON cs.section_id = i.section_id
        INNER JOIN dbo.rooms r            ON r.room_id = i.room_id
        WHERE i.is_active = 1
          AND cs.max_students > r.capacity
    )
    BEGIN
        THROW 50020, N'Sĩ số tối đa của lớp học phần vượt quá sức chứa phòng học.', 1;
    END;

    -- Kiểm tra trùng lịch phòng học hoặc trùng lịch giảng viên trong cùng học kỳ (BR07)
    IF EXISTS (
        SELECT 1
        FROM inserted i
        INNER JOIN dbo.course_sections cs_new ON cs_new.section_id = i.section_id
        INNER JOIN dbo.schedules sch_old
            ON sch_old.schedule_id <> i.schedule_id
           AND sch_old.is_active = 1
           AND sch_old.day_of_week = i.day_of_week
           AND sch_old.start_period <= i.end_period
           AND sch_old.end_period   >= i.start_period
        INNER JOIN dbo.course_sections cs_old ON cs_old.section_id = sch_old.section_id
        WHERE i.is_active = 1
          AND cs_old.semester_id = cs_new.semester_id
          AND cs_old.is_active = 1
          AND cs_old.status <> 'CANCELLED'
          AND (
              sch_old.room_id = i.room_id
              OR cs_old.lecturer_id = cs_new.lecturer_id
          )
    )
    BEGIN
        THROW 50021, N'Xung đột thời khóa biểu: trùng lịch phòng học hoặc giảng viên.', 1;
    END;
END;
GO

-- 5.2. Trigger ghi nhật ký audit_logs (định dạng JSON) cho bảng enrollments (UC05-UC08)
CREATE OR ALTER TRIGGER dbo.trg_enrollments_audit
ON dbo.enrollments
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO dbo.audit_logs (user_id, action, table_name, record_id, old_data, new_data, created_at)
    SELECT
        COALESCE(TRY_CAST(SESSION_CONTEXT(N'current_user_id') AS INT), s.user_id),
        CASE
            WHEN i.enrollment_id IS NOT NULL AND d.enrollment_id IS NULL THEN 'INSERT'
            WHEN i.enrollment_id IS NOT NULL AND d.enrollment_id IS NOT NULL THEN 'UPDATE'
            ELSE 'DELETE'
        END,
        'enrollments',
        CAST(COALESCE(i.enrollment_id, d.enrollment_id) AS VARCHAR(100)),
        CASE WHEN d.enrollment_id IS NOT NULL
             THEN (SELECT d.student_id, d.section_id, d.enrollment_type, d.status FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
             ELSE NULL
        END,
        CASE WHEN i.enrollment_id IS NOT NULL
             THEN (SELECT i.student_id, i.section_id, i.enrollment_type, i.status FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
             ELSE NULL
        END,
        SYSUTCDATETIME()
    FROM inserted i
    FULL OUTER JOIN deleted d ON i.enrollment_id = d.enrollment_id
    INNER JOIN dbo.students s ON s.student_id = COALESCE(i.student_id, d.student_id);
END;
GO

-- 5.3. Trigger ghi nhật ký audit_logs (định dạng JSON) khi nhập/sửa điểm (BR15)
CREATE OR ALTER TRIGGER dbo.trg_grades_audit
ON dbo.grades
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO dbo.audit_logs (user_id, action, table_name, record_id, old_data, new_data, created_at)
    SELECT
        COALESCE(TRY_CAST(SESSION_CONTEXT(N'current_user_id') AS INT), l.user_id),
        CASE
            WHEN i.grade_id IS NOT NULL AND d.grade_id IS NULL THEN 'INSERT'
            WHEN i.grade_id IS NOT NULL AND d.grade_id IS NOT NULL THEN 'UPDATE'
            ELSE 'DELETE'
        END,
        'grades',
        CAST(COALESCE(i.grade_id, d.grade_id) AS VARCHAR(100)),
        CASE WHEN d.grade_id IS NOT NULL
             THEN (SELECT d.enrollment_id, d.attendance_score, d.midterm_score, d.exam_score, d.final_score, d.letter_grade, d.grade_point FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
             ELSE NULL
        END,
        CASE WHEN i.grade_id IS NOT NULL
             THEN (SELECT i.enrollment_id, i.attendance_score, i.midterm_score, i.exam_score, i.final_score, i.letter_grade, i.grade_point FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
             ELSE NULL
        END,
        SYSUTCDATETIME()
    FROM inserted i
    FULL OUTER JOIN deleted d ON i.grade_id = d.grade_id
    INNER JOIN dbo.enrollments e      ON e.enrollment_id = COALESCE(i.enrollment_id, d.enrollment_id)
    INNER JOIN dbo.course_sections cs ON cs.section_id = e.section_id
    INNER JOIN dbo.lecturers l        ON l.lecturer_id = cs.lecturer_id;
END;
GO