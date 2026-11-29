const express = require('express');
const cors = require('cors');
const dotenv = require('dotenv');
const { createClient } = require('@supabase/supabase-js'); // Import Supabase client

dotenv.config();

const app = express();
const PORT = process.env.PORT || 5000;

// Middleware
app.use(cors());
// This is crucial for handling raw file buffers in the request body
app.use(express.json({ limit: '50mb' })); 
app.use(express.urlencoded({ limit: '50mb', extended: true }));

// Supabase Connection
const supabaseUrl = process.env.SUPABASE_URL;
const supabaseAnonKey = process.env.SUPABASE_ANON_KEY;
const supabase = createClient(supabaseUrl, supabaseAnonKey);

// Verify Supabase connection (optional, can be done via a simple query or health check)
// For now, we assume if keys are present, the client is configured.
console.log(supabase ? 'Supabase client initialized.' : 'Supabase client failed to initialize.');

// Routes

app.get('/', (req, res) => {
  res.json({ message: 'Actitracker API is running.', status: 'ok' });
});

// @route   POST /api/upload
// @desc    Upload a certificate file to Supabase Storage and save metadata to Postgres
app.post('/api/upload', async (req, res) => {
  try {
    const { title, points, dateOfEvent, file: fileData, fileName, fileType } = req.body;

    if (!fileData || !fileName || !fileType) {
      return res.status(400).json({ error: 'File data, name, and type are required' });
    }
    if (!title || !points || !dateOfEvent) {
      return res.status(400).json({ error: 'Title, points, and date of event are required' });
    }

    // Convert base64 fileData to a buffer or Blob
    const base64Content = fileData.split(';base64,').pop();
    const buffer = Buffer.from(base64Content, 'base64');
    const path = `${Date.now()}-${fileName.replace(/[^a-zA-Z0-9.]/g, '_')}`; // Sanitize file name

    // Upload to Supabase Storage
    const { data: uploadData, error: uploadError } = await supabase.storage
      .from('certificates') // Your Supabase bucket name
      .upload(path, buffer, {
        contentType: fileType,
        upsert: false,
      });

    if (uploadError) {
      console.error('Supabase upload error:', uploadError);
      return res.status(500).json({ error: 'File upload failed: ' + uploadError.message });
    }

    // Get public URL of the uploaded file
    const { data: publicUrlData } = supabase.storage
      .from('certificates')
      .getPublicUrl(path);

    const fileUrl = publicUrlData.publicUrl;

    // Insert metadata into PostgreSQL
// Insert metadata into PostgreSQL (Fixed Naming Mapping)
    const { data: newCertificate, error: insertError } = await supabase
      .from('certificates')
      .insert([
        {
          title,
          points: Number(points),
          date_of_event: new Date(dateOfEvent).toISOString(), // Map dateOfEvent -> date_of_event
          file_url: fileUrl,                                  // Map fileUrl -> file_url
        },
      ])
      .select(); // Return the inserted data

    if (insertError) {
      // If metadata insertion fails, attempt to delete the uploaded file from storage
      await supabase.storage.from('certificates').remove([path]);
      console.error('Supabase insert error:', insertError);
      return res.status(500).json({ error: 'Failed to save certificate metadata: ' + insertError.message });
    }

    res.status(201).json({
      message: 'Certificate uploaded and metadata saved successfully',
      certificate: newCertificate[0], // newCertificate is an array
    });

  } catch (error) {
    console.error('Error in /api/upload:', error.message);
    res.status(500).json({ error: 'Server error: ' + error.message });
  }
});

// @route   GET /api/certificates
// @desc    Get all certificates from Supabase Postgres
app.get('/api/certificates', async (req, res) => {
  try {
    // Update 'createdAt' to 'created_at' to match your database column
    const { data: certificates, error } = await supabase
      .from('certificates')
      .select('*')
      .order('created_at', { ascending: false }); // Assuming 'created_at' is a column in your table

    if (error) {
      console.error('Supabase fetch error:', error);
      return res.status(500).json({ error: 'Failed to fetch certificates: ' + error.message });
    }

    res.status(200).json(certificates);
  } catch (error) {
    console.error('Error in /api/certificates:', error.message);
    res.status(500).json({ error: 'Server error: ' + error.message });
  }
});

// @route   DELETE /api/certificates/:id
// @desc    Delete a certificate from Supabase Postgres and Storage
app.delete('/api/certificates/:id', async (req, res) => {
  try {
    const { id } = req.params;

    // First, retrieve the fileUrl to delete the file from storage
    const { data: certificate, error: fetchError } = await supabase
      .from('certificates')
      .select('fileUrl')
      .eq('id', id)
      .single();

    if (fetchError || !certificate) {
      console.error('Supabase fetch error for deletion:', fetchError);
      return res.status(404).json({ error: 'Certificate not found or unable to retrieve file URL' });
    }

    // Extract the path from the fileUrl for storage deletion
    const filePath = certificate.fileUrl.split('/').pop(); // Assumes the file name is the last part of the URL

    // Delete file from Supabase Storage
    const { error: storageError } = await supabase.storage
      .from('certificates')
      .remove([filePath]);

    if (storageError) {
      console.error('Supabase storage delete error:', storageError);
      // Decide if you want to proceed with DB deletion if storage deletion fails
      // For now, we'll log and continue to delete the DB record.
    }

    // Delete record from Supabase PostgreSQL
    const { error: deleteError } = await supabase
      .from('certificates')
      .delete()
      .eq('id', id);

    if (deleteError) {
      console.error('Supabase delete error:', deleteError);
      return res.status(500).json({ error: 'Failed to delete certificate record: ' + deleteError.message });
    }

    res.status(200).json({ message: 'Certificate deleted successfully' });
  } catch (error) {
    console.error('Error in /api/certificates/:id DELETE:', error.message);
    res.status(500).json({ error: 'Server error: ' + error.message });
  }
});

app.listen(PORT, () => {
  console.log(`Server is running on port ${PORT}`);
});