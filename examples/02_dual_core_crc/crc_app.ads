--  rujitsu example 02 -- CRC-16/CCITT application package.
--
--  Crc_App is emitted into its own .rjobj.  It names the already compiled
--  dependency specification (crc_math.ads) and calls across the object
--  boundary.  The linker resolves CRC_MATH.CRC16_STEP from crc_math.rjobj,
--  producing one image that runs on either CPU profile.

with Crc_Math;
use Crc_Math;

package Crc_App with SPARK_Mode is
   function Run (Seed : U32) return U32
   with
     Post => Run'Result <= 16#FFFF#;
end Crc_App;
