-----------------------------------------------------------------------------------------
-- PREPARACIÓN DE ENTORNOS 
-----------------------------------------------------------------------------------------
SET SERVEROUTPUT ON;

TRUNCATE TABLE PAGO_MOROSO;
TRUNCATE TABLE MEDICO_SERVICIO_COMUNIDAD;

-- Declaración de Variables BIND
VARIABLE b_anio_ref NUMBER;

-- Asignación dinámica del "año anterior"
EXEC :b_anio_ref := EXTRACT(YEAR FROM SYSDATE) - 1;

-----------------------------------------------------------------------------------------
-- BLOQUE PL/SQL ANÓNIMO PRINCIPAL
-----------------------------------------------------------------------------------------
DECLARE
    -- =======================================================
    -- CURSORES PARA EL CASO 1: CÁLCULO DE MOROSIDAD
    -- =======================================================
    CURSOR cur_morosos(p_anio NUMBER) IS
        SELECT 
            p.pac_run,
            p.dv_run,
            p.pnombre || ' ' || p.apaterno || ' ' || p.amaterno AS nombre_completo,
            p.fecha_nacimiento,
            a.ate_id,
            pa.fecha_venc_pago,
            pa.fecha_pago,
            e.nombre AS nombre_especialidad
        FROM paciente p
        JOIN atencion a ON p.pac_run = a.pac_run
        -- Aquí conectamos con la tabla correcta de pagos
        JOIN pago_atencion pa ON a.ate_id = pa.ate_id
        JOIN especialidad e ON a.esp_id = e.esp_id
        WHERE pa.fecha_pago > pa.fecha_venc_pago
          AND EXTRACT(YEAR FROM a.fecha_atencion) = p_anio; 
          
    CURSOR cur_descuentos IS
        SELECT anno_ini, anno_ter, porcentaje_descto
        FROM porc_descto_3ra_edad;
        
    -- =======================================================
    -- CURSORES PARA EL CASO 2: SERVICIO A LA COMUNIDAD
    -- =======================================================
    CURSOR cur_unidades IS
        SELECT uni_id, nombre AS nombre_unidad
        FROM unidad;
        
    CURSOR cur_medicos(p_id_unidad NUMBER, p_anio NUMBER) IS
        SELECT 
            m.med_run,
            m.dv_run,
            m.pnombre || ' ' || m.apaterno AS nombre_medico,
            COUNT(a.ate_id) AS total_atenciones
        FROM medico m
        LEFT JOIN atencion a ON m.med_run = a.med_run 
            AND EXTRACT(YEAR FROM a.fecha_atencion) = p_anio
        WHERE m.uni_id = p_id_unidad
        GROUP BY m.med_run, m.dv_run, m.pnombre, m.apaterno;
        
    -- =======================================================
    -- VARIABLES ESCALARES
    -- =======================================================
    v_dias_mora        NUMBER;
    v_multa_base       NUMBER;
    v_multa_total      NUMBER;
    v_edad_paciente    NUMBER;
    v_porcentaje_desc  NUMBER;
    v_destinacion      VARCHAR2(100);
    v_rut_medico_fmt   VARCHAR2(15);
    
BEGIN
    -- =======================================================
    -- EJECUCIÓN CASO 1: PROCESAR MOROSOS
    -- =======================================================
    FOR reg_moroso IN cur_morosos(:b_anio_ref) LOOP
        
        v_dias_mora := TRUNC(reg_moroso.fecha_pago - reg_moroso.fecha_venc_pago);
        
        -- Cálculo de la multa (Nombres exactos de las especialidades extraídos de tu BD)
        v_multa_base := CASE reg_moroso.nombre_especialidad
            WHEN 'Cirugía General' THEN 1450
            WHEN 'Dermatología' THEN 1450
            WHEN 'Ortopedia y Traumatología' THEN 1300
            WHEN 'Inmunología' THEN 1950
            WHEN 'Otorrinolaringología' THEN 1950
            WHEN 'Fisiatría' THEN 2500
            WHEN 'Medicina Interna' THEN 2500
            WHEN 'Medicina General' THEN 1850
            WHEN 'Neurología' THEN 2500
            WHEN 'Cirugía Digestiva' THEN 2750
            WHEN 'Reumatología' THEN 2750
            ELSE 2900 
        END;
        
        v_edad_paciente := TRUNC(MONTHS_BETWEEN(SYSDATE, reg_moroso.fecha_nacimiento) / 12);
        v_porcentaje_desc := 0; 
        
        FOR reg_desc IN cur_descuentos LOOP
            IF v_edad_paciente BETWEEN reg_desc.anno_ini AND reg_desc.anno_ter THEN
                v_porcentaje_desc := reg_desc.porcentaje_descto;
                EXIT; 
            END IF;
        END LOOP;
        
        v_multa_total := ROUND((v_dias_mora * v_multa_base) * (1 - (v_porcentaje_desc / 100)));
        
        -- Inserción usando las columnas correctas de PAGO_MOROSO
        INSERT INTO pago_moroso (
            pac_run, pac_dv_run, pac_nombre, ate_id, fecha_venc_pago,
            fecha_pago, dias_morosidad, especialidad_atencion, monto_multa
        ) VALUES (
            reg_moroso.pac_run, reg_moroso.dv_run, reg_moroso.nombre_completo, reg_moroso.ate_id,
            reg_moroso.fecha_venc_pago, reg_moroso.fecha_pago, v_dias_mora,
            reg_moroso.nombre_especialidad, v_multa_total
        );
    END LOOP;
    
    -- =======================================================
    -- EJECUCIÓN CASO 2: ASIGNAR MÉDICOS (Cursores Anidados)
    -- =======================================================
    FOR reg_unidad IN cur_unidades LOOP
        FOR reg_medico IN cur_medicos(reg_unidad.uni_id, :b_anio_ref) LOOP
            
            -- Los nombres de las unidades están en MAYÚSCULAS en tu base de datos
            IF reg_unidad.nombre_unidad IN ('ATENCIÓN ADULTO', 'ATENCIÓN AMBULATORIA') THEN
                v_destinacion := 'Servicio de Atención Primaria de Urgencia (SAPU)';
                
            ELSIF reg_unidad.nombre_unidad = 'ATENCIÓN URGENCIA' AND reg_medico.total_atenciones <= 3 THEN
                v_destinacion := 'Servicio de Atención Primaria de Urgencia (SAPU)';
                
            ELSIF reg_unidad.nombre_unidad = 'ATENCIÓN URGENCIA' AND reg_medico.total_atenciones > 3 THEN
                v_destinacion := 'Hospitales del área de la Salud Pública';
                
            ELSIF reg_unidad.nombre_unidad IN ('CIRUGÍA', 'CIRUGÍA PLÁSTICA') AND reg_medico.total_atenciones > 3 THEN
                v_destinacion := 'Hospitales del área de la Salud Pública';
                
            ELSIF reg_unidad.nombre_unidad = 'PSIQUIATRÍA Y SALUD MENTAL' THEN
                v_destinacion := 'Centros de Salud Familiar (CESFAM)';
                
            ELSE
                v_destinacion := 'Consultorios Generales';
            END IF;
            
            -- Damos formato al RUT uniendo número y dígito verificador para insertarlo
            v_rut_medico_fmt := TO_CHAR(reg_medico.med_run) || '-' || reg_medico.dv_run;
            
            INSERT INTO medico_servicio_comunidad (
                unidad, run_medico, nombre_medico, total_aten_medicas, destinacion
            ) VALUES (
                reg_unidad.nombre_unidad, v_rut_medico_fmt, reg_medico.nombre_medico,
                reg_medico.total_atenciones, v_destinacion
            );
        END LOOP;
    END LOOP;
    
    -- Consolidamos transacciones
    COMMIT;
    DBMS_OUTPUT.PUT_LINE('Proceso finalizado: Los datos fueron insertados correctamente.');
    
EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('Error crítico en el bloque PL/SQL: ' || SQLERRM);
END;
/
-- Para el Caso 1 (Ordenado por fecha de vencimiento y luego apellido)
SELECT * FROM PAGO_MOROSO 
ORDER BY fecha_venc_pago ASC, pac_nombre ASC;

-- Para el Caso 2 (Ordenado por unidad y apellido del médico)
SELECT * FROM MEDICO_SERVICIO_COMUNIDAD 
ORDER BY unidad ASC, nombre_medico ASC;