import { createClient } from '@supabase/supabase-js';
import { readConfig } from './config';

const { supabaseUrl, supabaseAnonKey } = readConfig(import.meta.env);

export const supabase = createClient(supabaseUrl, supabaseAnonKey);
